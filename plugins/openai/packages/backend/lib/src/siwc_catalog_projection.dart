import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart'
    show ModelReasoningEffort;

import 'siwc_http.dart';
import 'siwc_session.dart';

/// Projects one SIWC models response. Unknown fields are not catalog metadata.
/// [session] guards against publishing private values reflected by the service.
ModelCatalogSnapshot projectSiwcCatalog(
  Map<String, dynamic> catalog,
  SiwcSession session, {
  void Function(String)? onDiagnostic,
}) {
  final models = catalog['models'];
  if (models is! List<Object?>) {
    // Keep shape evidence for the text probe, not an API-key envelope fallback.
    if (onDiagnostic != null) {
      final data = catalog['data'];
      final first = data is List && data.isNotEmpty ? data.first : null;
      onDiagnostic(
        'Probe: stage=catalog condition=models-not-array '
        'models=${_fieldKind(catalog, 'models')} data=${_fieldKind(catalog, 'data')} '
        'objectIsList=${catalog['object'] == 'list'} '
        'entries=${data is List ? data.length : 0} '
        'firstId=${_fieldKind(first, 'id')} firstObjectIsModel=${first is Map && first['object'] == 'model'} '
        'firstVisibility=${_fieldKind(first, 'visibility')} firstSlug=${_fieldKind(first, 'slug')}',
      );
    }
    throw SiwcFailure.malformedResponse;
  }
  if (catalog['error'] != null) {
    onDiagnostic?.call('Probe: stage=catalog condition=error-present');
    throw SiwcFailure.malformedResponse;
  }
  // Hidden rows still cost parsing work. Bound the whole array before filtering.
  if (models.length > modelCatalogMaxModels) {
    onDiagnostic?.call('Probe: stage=catalog condition=too-many-entries');
    throw SiwcFailure.malformedResponse;
  }

  final visible = <ModelCatalogEntry>[];
  for (var index = 0; index < models.length; index++) {
    final entry = models[index];
    final visibility = entry is Map<String, Object?>
        ? entry['visibility']
        : null;
    if (entry is! Map<String, Object?> ||
        visibility is! String ||
        visibility.trim().isEmpty) {
      onDiagnostic?.call(
        'Probe: stage=catalog.entry condition=${entry is Map ? 'invalid-visibility' : 'not-object'} '
        'index=$index visibility=${_fieldKind(entry, 'visibility')} slug=${_fieldKind(entry, 'slug')} id=${_fieldKind(entry, 'id')}',
      );
      throw SiwcFailure.malformedResponse;
    }
    if (visibility != 'list') continue;
    final slug = entry['slug'];
    if (slug is! String || !session.safeModelId(slug)) {
      onDiagnostic?.call(
        'Probe: stage=catalog.entry condition=invalid-visible-slug index=$index slug=${_fieldKind(entry, 'slug')}',
      );
      throw SiwcFailure.malformedResponse;
    }
    final name = entry['display_name'];
    if (name != null &&
        (name is! String ||
            name.length > modelCatalogMaxDisplayNameLength ||
            name.trim().isEmpty ||
            _unsafeLabel.hasMatch(name) ||
            session.containsPrivateValue(name))) {
      onDiagnostic?.call(
        'Probe: stage=catalog.entry condition=invalid-display-name index=$index',
      );
      throw SiwcFailure.malformedResponse;
    }
    visible.add(
      ModelCatalogEntry(
        modelId: slug,
        displayName: name as String?,
        description: null, // Not a documented SIWC model-list field.
        supportedReasoningEfforts: switch (slug) {
          'gpt-6.2-astra' || 'gpt-6.2-sol' => _lowThroughMax,
          'gpt-6.1-terra' || 'gpt-6-luna' => _noneAndLowThroughMax,
          _ => null,
        },
      ),
    );
  }
  final ModelCatalogSnapshot snapshot;
  try {
    // The contract checks uniqueness and aggregate bounds across visible rows.
    snapshot = ModelCatalogSnapshot(models: visible);
  } on FormatException {
    onDiagnostic?.call('Probe: stage=catalog condition=invalid-snapshot');
    throw SiwcFailure.malformedResponse;
  }
  onDiagnostic?.call(
    'Probe: stage=discovery condition=catalog-validated entries=${models.length} visible=${visible.length}',
  );
  return snapshot;
}

/// Chooses an exact ID from a projected SIWC observation. A preference only
/// overrides server order if no model was explicitly requested.
String selectSiwcCatalogModel(
  ModelCatalogSnapshot catalog, {
  String? model,
  String? preferredModel,
  void Function(String)? onDiagnostic,
}) {
  final target = model ?? preferredModel;
  for (final entry in catalog.models) {
    if (entry.modelId == target) return entry.modelId;
  }
  if (model == null && catalog.models.isNotEmpty) {
    return catalog.models.first.modelId;
  }
  onDiagnostic?.call(
    'Probe: stage=selection condition=${catalog.models.isEmpty ? 'no-visible-model' : 'requested-model-not-visible'}',
  );
  throw SiwcFailure.unsupported;
}

// The deployment checklist enumerates complete explicit effort sets for these
// exact model IDs. These are documentation hints, not per-account observations.
final _lowThroughMax = ModelCatalogReasoningEfforts(
  values: [
    ModelReasoningEffort.low.name,
    ModelReasoningEffort.medium.name,
    ModelReasoningEffort.high.name,
    ModelReasoningEffort.xhigh.name,
    ModelReasoningEffort.max.name,
  ],
);
final _noneAndLowThroughMax = ModelCatalogReasoningEfforts(
  values: [ModelReasoningEffort.none.name, ..._lowThroughMax.values],
);

// Labels may contain ordinary Unicode text, but not invisible control/format
// characters (including bidi overrides), unpaired surrogates or line breaks.
final _unsafeLabel = RegExp(r'[\p{Cc}\p{Cf}\p{Cs}\p{Zl}\p{Zp}]', unicode: true);

String _fieldKind(Object? object, String key) {
  if (object is! Map || !object.containsKey(key)) return 'absent';
  return switch (object[key]) {
    null => 'null',
    String() => 'string',
    List() => 'array',
    Map() => 'object',
    bool() => 'boolean',
    num() => 'number',
    _ => 'other',
  };
}
