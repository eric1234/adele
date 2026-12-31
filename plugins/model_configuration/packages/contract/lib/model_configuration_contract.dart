/// Model Configuration's owning-backend services. Neither resolves a Run binding.
library;

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_catalog.dart' as catalog;
import 'package:adele_model_provider/adele_model_provider.dart' as provider;
import 'package:adele_plugin_api/adele_plugin_api.dart' as api;
import 'package:adele_settings/adele_settings.dart' as settings;

part 'model_configuration_contract.g.dart';

@AdeleService('modelPresetCatalog')
abstract interface class ModelPresetCatalogService {
  @AdeleMethod('readPresets')
  Future<ModelPresetCatalogSnapshot> readPresets();
}

/// An authored reference to one provider-local model, not a live binding.
@AdeleValue('modelPresetCatalog.modelReference')
final class ModelPresetModelReference {
  const ModelPresetModelReference({
    required this.providerId,
    required this.modelId,
  });

  final String providerId;
  final String modelId;
}

@AdeleValue('modelPresetCatalog.definition')
final class ModelPresetDefinition {
  ModelPresetDefinition({
    required this.presetId,
    required this.name,
    required this.description,
    required this.model,
    required this.reasoningEffort,
  }) {
    _validatePresetId(presetId);
    _validateEffort(reasoningEffort);
  }

  final String presetId;
  final String name;
  final String? description;
  final ModelPresetModelReference model;

  /// Canonical effort name, or null when no effort was authored.
  final String? reasoningEffort;
}

void _validateEffort(String? effort) {
  if (effort != null &&
      !provider.ModelReasoningEffort.values.any((e) => e.name == effort)) {
    throw const FormatException('Invalid Model Preset reasoning effort.');
  }
}

void _validatePresetId(String id) {
  try {
    settings.ConfigurationRecordId(id);
  } on FormatException {
    throw const FormatException('Invalid Model Preset record ID.');
  }
}

@AdeleValue('modelPresetCatalog.snapshot')
final class ModelPresetCatalogSnapshot {
  ModelPresetCatalogSnapshot({
    required List<ModelPresetDefinition> presets,
    required this.isComplete,
  }) : presets = List<ModelPresetDefinition>.unmodifiable(presets);

  /// Current definitions in stable record ID order; names need not be unique.
  final List<ModelPresetDefinition> presets;

  /// False when records were omitted, even if [presets] is empty.
  final bool isComplete;
}

@AdeleFailure('modelPresetCatalog.failure')
final class ModelPresetCatalogFailure implements Exception {
  const ModelPresetCatalogFailure({
    required this.code,
    required this.message,
    this.details = const {},
  });

  final String code;
  final String message;
  final Map<String, Object?> details;
}

abstract final class ModelPresetSelectionLimits {
  static const int maxSessionIdLength = 512;
  static const int maxRevision = 2147483647;
}

@AdeleService('modelPresetSelection')
abstract interface class ModelPresetSelectionService {
  /// Reads stored state without consulting configuration or changing it.
  @AdeleMethod('readSessionSelection')
  Future<ModelPresetSelectionSnapshot> readSessionSelection(String sessionId);

  /// Reconciles against one fresh observation of configured presets, not
  /// provider availability. Only a complete catalog can replace a null or
  /// missing choice with the first preset, or clear a deleted final choice.
  /// Unchanged selections are not written. After an uncertain write, use
  /// [readSessionSelection] to reconcile, not another resolution.
  @AdeleMethod('resolveSessionSelection')
  Future<ModelPresetSelectionResolution> resolveSessionSelection(
    String sessionId,
  );

  /// Explicitly writes against the observed revision, even for the same ID.
  /// Null clears without a catalog read; a non-null ID must be observed.
  /// Reconcile an uncertain write by reading; never automatically retry it.
  @AdeleMethod('updateSessionSelection')
  Future<ModelPresetSelectionSnapshot> updateSessionSelection(
    String sessionId,
    String? selectedPresetId,
    int expectedRevision,
  );
}

@AdeleValue('modelPresetSelection.choice')
final class ModelPresetSelectionChoice {
  ModelPresetSelectionChoice({
    required this.presetId,
    required this.name,
    required this.model,
    required this.reasoningEffort,
  }) {
    _validatePresetId(presetId);
    _validateEffort(reasoningEffort);
    // Enforce the authored reference constraints without rewriting either ID.
    if (model.providerId.length > 1024 ||
        model.modelId.length > catalog.modelCatalogMaxModelIdLength ||
        model.modelId.trim().isEmpty ||
        model.modelId.codeUnits.any((unit) => unit < 0x20 || unit == 0x7f)) {
      throw const FormatException('Invalid Model Preset reference.');
    }
    try {
      api.validateAdelePublicId(model.providerId, label: 'provider ID');
    } on FormatException {
      throw const FormatException('Invalid Model Preset provider ID.');
    }
  }

  final String presetId;

  /// Full authored name, not a formatted presentation label.
  final String name;
  final ModelPresetModelReference model;

  /// Null is unspecified; `none` is an explicit request.
  final String? reasoningEffort;

  static int compare(
    ModelPresetSelectionChoice a,
    ModelPresetSelectionChoice b,
  ) {
    String key(ModelPresetSelectionChoice choice) {
      final name = choice.name.trim();
      return name.isEmpty ? choice.presetId : name;
    }

    final order = key(a).compareTo(key(b));
    return order == 0 ? a.presetId.compareTo(b.presetId) : order;
  }
}

@AdeleValue('modelPresetSelection.resolution')
final class ModelPresetSelectionResolution {
  ModelPresetSelectionResolution({
    required this.selection,
    required this.isComplete,
    required List<ModelPresetSelectionChoice> choices,
  }) : choices = List<ModelPresetSelectionChoice>.unmodifiable(choices) {
    final ids = <String>{};
    ModelPresetSelectionChoice? previous;
    for (final choice in this.choices) {
      if (!ids.add(choice.presetId) ||
          (previous != null &&
              ModelPresetSelectionChoice.compare(previous, choice) > 0)) {
        throw const FormatException('Invalid Model Preset choices.');
      }
      previous = choice;
    }
    if (isComplete &&
        (ids.isEmpty
            ? selection.selectedPresetId != null
            : !ids.contains(selection.selectedPresetId))) {
      throw const FormatException('Inconsistent Model Preset selection.');
    }
  }

  /// Authoritative state as read or after an acknowledged automatic change.
  final ModelPresetSelectionSnapshot selection;

  /// If false, observed choices are usable but an omitted ID or null selection
  /// is unresolved, even if [choices] is empty.
  final bool isComplete;

  /// From the same observation, ordered by full trimmed name (ID if blank)
  /// using [String.compareTo], then stable preset ID.
  final List<ModelPresetSelectionChoice> choices;
}

@AdeleValue('modelPresetSelection.snapshot')
final class ModelPresetSelectionSnapshot {
  ModelPresetSelectionSnapshot({
    required this.sessionId,
    required this.selectedPresetId,
    required this.revision,
  }) {
    if (sessionId.isEmpty ||
        sessionId.trim() != sessionId ||
        sessionId.length > ModelPresetSelectionLimits.maxSessionIdLength ||
        revision < 0 ||
        revision > ModelPresetSelectionLimits.maxRevision ||
        (revision == 0 && selectedPresetId != null)) {
      throw const FormatException('Invalid Model Preset selection snapshot.');
    }
    if (selectedPresetId != null) _validatePresetId(selectedPresetId!);
  }

  final String sessionId;

  /// May identify a subsequently deleted preset. Null is no preference.
  final String? selectedPresetId;

  /// Zero denotes no stored row; clearing retains a positive revision.
  final int revision;
}

/// `outcome_uncertain` means an unacknowledged write, not a known rollback.
/// All other selection failures precede submission of the mutation.
@AdeleFailure('modelPresetSelection.failure')
final class ModelPresetSelectionFailure implements Exception {
  const ModelPresetSelectionFailure({
    required this.code,
    required this.message,
    this.details = const {},
  });

  final String code;
  final String message;
  final Map<String, Object?> details;
}
