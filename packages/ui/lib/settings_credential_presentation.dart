import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:flutter/widgets.dart';

/// Selected by one saved record's declared managed slot, never by discovery order.
final settingsCredentialPresentationContributions =
    ExtensionPoint<SettingsCredentialPresentationContribution>(
      'dev.adele.ui.settings-credential-presentation',
    );

final class SettingsCredentialPresentationContribution {
  const SettingsCredentialPresentationContribution({
    required this.createPresentation,
  });

  final Widget Function(SettingsCredentialPresentationContext)
  createPresentation;
}

/// Identity for the owning contract, not an edit handle or a credential grant.
abstract interface class SettingsCredentialPresentationContext {
  String get recordId;
}
