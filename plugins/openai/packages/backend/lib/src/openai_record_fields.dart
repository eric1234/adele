const openAiProviderCollection = 'providers';
const openAiDisplayNameField = 'display-name';

final _asciiControls = RegExp(r'[\x00-\x1f\x7f]');

/// Validate, but do not normalize, the configured name.
String? openAiRecordDisplayName(Map<String, Object> values) {
  final name = values[openAiDisplayNameField];
  return name is String &&
          name.trim().isNotEmpty &&
          !_asciiControls.hasMatch(name)
      ? name
      : null;
}
