import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_plugin_backend_support/adele_backend_records.dart';

import 'openai_record_fields.dart';

/// Nonsecret semantic identity. This value is not a credential or a route.
final class OpenAiSiwcConfiguration implements OpenAiRecordConfiguration {
  OpenAiSiwcConfiguration._(this.recordId, this.displayName)
    : providerId = ProviderId('$recordType.$recordId'),
      catalogProviderId = ProviderId('$recordType.model-catalog.$recordId');

  static const collection = openAiProviderCollection;
  static const recordType = 'dev.adele.openai.siwc';
  static const slot = 'session';
  static const displayNameField = openAiDisplayNameField;

  @override
  final String recordId;
  @override
  final String displayName;
  @override
  final ProviderId providerId;
  @override
  final ProviderId catalogProviderId;

  /// The host validates structural identity. A plugin-level rejection affects
  /// only that record; the callback never receives supplied field values.
  static List<OpenAiSiwcConfiguration> fromRecords(
    AdeleBackendRecords records, {
    void Function(String recordId, String code)? onRejected,
  }) {
    final result = <OpenAiSiwcConfiguration>[];
    for (final record in records.records) {
      if (record['collection'] != collection || record['type'] != recordType) {
        continue;
      }
      final id = record['id']! as String;
      final values = record['values']! as Map<String, Object>;
      final name = openAiRecordDisplayName(values);
      if (values.length != 1 || name == null) {
        onRejected?.call(id, 'openai_siwc_record_invalid_values');
        continue;
      }
      result.add(OpenAiSiwcConfiguration._(id, name));
    }
    result.sort((a, b) => a.recordId.compareTo(b.recordId));
    return List.unmodifiable(result);
  }
}
