import 'package:adele_plugin_api/adele_plugin_api.dart';

/// A consumer's semantic namespace and local key, independent of any live view.
final class PresentationPreferenceKey {
  PresentationPreferenceKey(this.owner, this.key) {
    if (owner.length > 255) {
      throw const FormatException('Presentation preference owner is too long.');
    }
    validateAdelePublicId(owner, label: 'presentation preference owner');
    if (key.length > 64 || !_localKey.hasMatch(key)) {
      throw const FormatException('Invalid presentation preference key.');
    }
  }

  static final _localKey = RegExp(r'^[a-z][a-z0-9]*(?:-[a-z0-9]+)*$');
  final String owner;
  final String key;

  @override
  bool operator ==(Object other) =>
      other is PresentationPreferenceKey &&
      other.owner == owner &&
      other.key == key;

  @override
  int get hashCode => Object.hash(owner, key);
}
