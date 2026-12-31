import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_run_model_preference.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';

/// Captures authored values only. The host resolves and retains the Run binding.
final class ModelPresetRunPreferenceBackend
    implements RemoteRunModelPreferenceService {
  const ModelPresetRunPreferenceBackend(this._selection);

  final ModelPresetSelectionService _selection;

  @override
  Future<RemoteRunModelPreference?> captureRun(
    String sessionId,
    String runId,
  ) async {
    SessionId(sessionId);
    RunId(runId);

    final ModelPresetSelectionResolution resolution;
    try {
      resolution = await _selection.resolveSessionSelection(sessionId);
    } on Object {
      throw StateError('Model Preset selection could not be resolved.');
    }
    final selection = resolution.selection;
    if (selection.sessionId != sessionId) {
      throw StateError('Model Preset selection does not match the Session.');
    }
    // Only a complete empty observation establishes absence. An incomplete
    // catalog must positively identify the selected definition for this Run.
    if (resolution.isComplete && resolution.choices.isEmpty) return null;
    final preset = resolution.choices.singleWhere(
      (choice) => choice.presetId == selection.selectedPresetId,
      orElse: () => throw StateError(
        'Model Preset selection is unresolved in the incomplete catalog.',
      ),
    );
    // The public value enforces ProviderId, exact model and effort semantics.
    return RemoteRunModelPreference(
      providerId: preset.model.providerId,
      modelId: preset.model.modelId,
      reasoningEffort: preset.reasoningEffort,
    );
  }
}
