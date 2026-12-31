import 'package:adele_orchestration/remote_inference_context.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';

import 'agent_selection_backend.dart';

/// Returns only the selected Agent's instructions; the host owns the Run capture.
final class AgentInferenceContextBackend
    implements RemoteRunBoundInferenceContextSourceService {
  const AgentInferenceContextBackend(this._selection);

  final AgentSelectionBackend _selection;

  @override
  Future<List<RemoteInferenceInstruction>> captureRun(
    String sessionId,
    String runId,
  ) async {
    final ({
      AgentSelectionResolution resolution,
      AgentDefinition? selectedAgent,
    })
    result;
    try {
      result = await _selection.resolveSessionSelectionWithDefinition(
        sessionId,
      );
    } on Object {
      throw StateError('Agent selection could not be resolved.');
    }
    final agent = result.selectedAgent;
    if (agent == null) {
      if (result.resolution.isComplete) return const [];
      throw StateError(
        'Agent selection is unresolved in the incomplete catalog.',
      );
    }
    if (agent.instructions.trim().isEmpty) return const [];
    return [
      RemoteInferenceInstruction(
        key: 'instructions',
        text: agent.instructions,
        revision: null,
      ),
    ];
  }
}
