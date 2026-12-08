import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'conservative_tool_policy_fixture.dart';

extension PolicyChat on PolicyFixture {
  Future<(SessionExecutionController, RunId)> runChat() async {
    chat.sessions.obtain(session.id).appendUserMessage('Exercise the tool.');
    final controller = SessionExecutionController(
      runtime: runtime,
      session: session,
      directModel: RunModelPreference(
        providerId: policyModelId,
        modelId: 'fixture-model',
      ),
    );
    addTearDown(controller.close);
    final runId = await controller.startRun();
    await controller.activeRunFuture;
    return (controller, runId);
  }

  Future<void> expectChatDecision(
    EffectDescription effects,
    ToolPolicyDecision expected, {
    bool retireWhileWaiting = false,
  }) async {
    tool.effects = effects;
    final (controller, runId) = await runChat();
    if (expected == ToolPolicyDecision.ask) {
      expect(controller.stateForRun(runId), RunState.waiting);
      expect(tool.executions, 0);
      final approval = controller.pendingApproval!;
      // A completed decision retains its invocation through stock retirement.
      if (retireWhileWaiting) {
        await runtime.plugins.close();
        expect(runtime.extensions.discover(toolAuthorizationPolicies), isEmpty);
      }
      expect(controller.resolveApproval(approval, approved: true), isTrue);
      await controller.activeRunFuture;
    }
    expect(controller.failure, isNull);
    expect(controller.stateForRun(runId), RunState.completed);
    expect(controller.pendingApproval, isNull);
    final invocation = controller.activityForRun(runId)!.tools.single;
    expect(invocation.canonicalArguments, {'command': 'echo harmless'});
    expect(invocation.effects!.effects, effects.effects);
    expect(invocation.effects!.uncertainty, effects.uncertainty);
    final approvals = invocation.changes.where(
      (change) => change.kind == ToolActivityKind.approvalRequested,
    );
    expect(
      approvals,
      expected == ToolPolicyDecision.ask ? hasLength(1) : isEmpty,
    );
    expect(tool.executions, expected == ToolPolicyDecision.deny ? 0 : 1);
    expect(channels.modelRequests, hasLength(2));
    final input = channels.modelRequests.last['input']! as List<Object?>;
    final outcome =
        input.cast<Map<String, Object?>>().singleWhere(
              (item) => item['kind'] == 'toolOutcome',
            )['toolOutcome']
            as Map<String, Object?>;
    expect(
      outcome['status'],
      expected == ToolPolicyDecision.deny ? 'rejected' : 'success',
    );
    expect(channels.environmentRequests, 1);
    await controller.close();
  }
}
