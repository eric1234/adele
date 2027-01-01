import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/commands.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';

import 'backend_host_protocol.dart';

/// One prepared installation, without activation, configured values, or source data.
final class PreparedPluginInstallation {
  factory PreparedPluginInstallation({
    required PluginMetadata metadata,
    required Directory installationDirectory,
    required Uri? backendArtifactUri,
    Iterable<CapabilityKey> backendConsumedCapabilities = const [],
    Iterable<RecordTypeId> backendConsumedRecordTypes = const [],
    Iterable<PreparedRecordApplyHandler> backendRecordApplyHandlers = const [],
    Iterable<PreparedBackendCredentialSlots> backendConsumedCredentialSlots =
        const [],
    Iterable<PreparedBackendCredentialSlots> backendManagedCredentialSlots =
        const [],
    Iterable<ExtensionId> authorizationPolicies = const [],
    Map<ExtensionId, SettingId> authorizationPolicyEnabledSettings = const {},
    ExtensionId? runModelPreferenceSource,
    PreparedFrontendComponent? frontend,
    PreparedSettingsSchema? settingsSchema,
    PreparedRecordsSchema? recordsSchema,
  }) {
    final installation = PreparedPluginInstallation._(
      metadata: metadata,
      installationDirectory: installationDirectory,
      backendArtifactUri: backendArtifactUri,
      backendConsumedCapabilities: backendConsumedCapabilities,
      backendConsumedRecordTypes: backendConsumedRecordTypes,
      backendRecordApplyHandlers: backendRecordApplyHandlers,
      backendConsumedCredentialSlots: backendConsumedCredentialSlots,
      backendManagedCredentialSlots: backendManagedCredentialSlots,
      authorizationPolicies: authorizationPolicies,
      authorizationPolicyEnabledSettings: authorizationPolicyEnabledSettings,
      runModelPreferenceSource: runModelPreferenceSource,
      frontend: frontend,
      settingsSchema: settingsSchema,
      recordsSchema: recordsSchema,
    );
    frontend?._validateSettingsExtensions(
      metadata.id,
      recordsSchema,
      installation.backendRecordApplyHandlers,
    );
    return installation;
  }

  // Discovery retains unavailable expectations alongside explicit catalog issues.
  PreparedPluginInstallation._({
    required this.metadata,
    required this.installationDirectory,
    required this.backendArtifactUri,
    Iterable<CapabilityKey> backendConsumedCapabilities = const [],
    Iterable<RecordTypeId> backendConsumedRecordTypes = const [],
    Iterable<PreparedRecordApplyHandler> backendRecordApplyHandlers = const [],
    Iterable<PreparedBackendCredentialSlots> backendConsumedCredentialSlots =
        const [],
    Iterable<PreparedBackendCredentialSlots> backendManagedCredentialSlots =
        const [],
    Iterable<ExtensionId> authorizationPolicies = const [],
    Map<ExtensionId, SettingId> authorizationPolicyEnabledSettings = const {},
    this.runModelPreferenceSource,
    bool allowUnavailableExpectations = false,
    this.frontend,
    this.settingsSchema,
    this.recordsSchema,
  }) : authorizationPolicies = _authorizationPolicyIds(authorizationPolicies),
       authorizationPolicyEnabledSettings = Map.unmodifiable(
         authorizationPolicyEnabledSettings,
       ),
       backendConsumedCapabilities = _backendConsumedCapabilityKeys(
         backendConsumedCapabilities,
       ),
       backendConsumedRecordTypes = _backendConsumedRecordTypeIds(
         backendConsumedRecordTypes,
         owner: metadata.id,
         schema: recordsSchema,
       ),
       backendRecordApplyHandlers = PreparedRecordApplyHandler.snapshot(
         backendRecordApplyHandlers,
       ),
       backendConsumedCredentialSlots = List.unmodifiable(
         backendConsumedCredentialSlots.take(maxBackendCredentialSlotTypes + 1),
       ),
       backendManagedCredentialSlots = List.unmodifiable(
         backendManagedCredentialSlots.take(maxBackendCredentialSlotTypes + 1),
       ) {
    if (!allowUnavailableExpectations && backendArtifactUri == null) {
      if (this.authorizationPolicies.isNotEmpty) {
        throw const FormatException(
          'authorizationPolicies requires a backend component.',
        );
      }
      if (runModelPreferenceSource != null) {
        throw const FormatException(
          'runModelPreferenceSource requires a backend component.',
        );
      }
    }
    if (this.authorizationPolicyEnabledSettings.isNotEmpty) {
      if (!this.authorizationPolicies.toSet().containsAll(
        this.authorizationPolicyEnabledSettings.keys,
      )) {
        throw const FormatException(
          'An enabledSettingId requires a declared authorization policy.',
        );
      }
      final booleanSettings = _ownedBooleanSettingIds(
        metadata.id,
        settingsSchema,
      );
      for (final setting in this.authorizationPolicyEnabledSettings.values) {
        _validatePolicySetting(setting, booleanSettings);
      }
    }
    _validateBackendCredentialSlots(
      this.backendConsumedCredentialSlots,
      kind: RecordCredentialKind.secretText,
      owner: metadata.id,
      schema: recordsSchema,
      consumedRecordTypes: this.backendConsumedRecordTypes,
    );
    _validateBackendCredentialSlots(
      this.backendManagedCredentialSlots,
      kind: RecordCredentialKind.managed,
      owner: metadata.id,
      schema: recordsSchema,
      consumedRecordTypes: this.backendConsumedRecordTypes,
    );
    _validateApplyConsumption(
      this.backendRecordApplyHandlers,
      this.backendConsumedRecordTypes,
    );
    if (backendArtifactUri == null &&
        this.backendConsumedCapabilities.isNotEmpty) {
      throw const FormatException(
        'consumesCapabilities requires a backend component.',
      );
    }
    if (backendArtifactUri == null &&
        this.backendConsumedRecordTypes.isNotEmpty) {
      throw const FormatException(
        'consumesRecordTypes requires a backend component.',
      );
    }
    if (settingsSchema?.definitions.any(
          (definition) => definition.owner.value != metadata.id.value,
        ) ??
        false) {
      throw const FormatException('Settings schema owner must match PluginId.');
    }
    if (recordsSchema?.definitions.any(
          (definition) => definition.owner != metadata.id,
        ) ??
        false) {
      throw const FormatException('Records schema owner must match PluginId.');
    }
  }

  static const maxBackendConsumedCapabilities = 128;
  static const maxBackendConsumedRecordTypes = 128;
  static const maxBackendCredentialSlotTypes = 128;

  final PluginMetadata metadata;
  final Directory installationDirectory;
  final Uri? backendArtifactUri;

  /// Expected backend policy registrations, not ready advertisements or grants.
  /// Discovery retains these IDs even when the backend is absent or rejected;
  /// callers must also check [PreparedPluginCatalog.issues] for policy failures.
  final List<ExtensionId> authorizationPolicies;

  /// Valid optional conditions on those installed identities, not effective values.
  /// Invalid references leave policy-specific catalog issues, never opt-outs.
  final Map<ExtensionId, SettingId> authorizationPolicyEnabledSettings;

  /// Expected Run model-preference registration from this exact installation,
  /// not a live registration. Discovery retains it if the backend is rejected.
  /// Check [PreparedPluginCatalogIssue.isRunModelPreferenceSourceIssue] as well:
  /// a malformed or excluded declaration cannot establish absence.
  final ExtensionId? runModelPreferenceSource;

  /// Backend-only consumption declarations, not provider advertisements,
  /// activation dependencies, or authority grants.
  final List<CapabilityKey> backendConsumedCapabilities;

  /// Exact types declared by this installation, requested for backend startup.
  /// This grants no credential access, provider activation, or frontend access.
  final List<RecordTypeId> backendConsumedRecordTypes;

  /// Host-only application controls for exact owned and consumed record types.
  final List<PreparedRecordApplyHandler> backendRecordApplyHandlers;

  /// Separately requested secret-text slots of exact consumed record types.
  /// Managed slots are ineligible for this backend read declaration.
  final List<PreparedBackendCredentialSlots> backendConsumedCredentialSlots;

  /// Separately requested managed slots, for captured reads and lifecycle operations.
  final List<PreparedBackendCredentialSlots> backendManagedCredentialSlots;
  final PreparedFrontendComponent? frontend;

  /// Whether the backend requests any actual credential slot in either family.
  bool get hasBackendCredentialAccess =>
      backendConsumedCredentialSlots.any((entry) => entry.slots.isNotEmpty) ||
      hasBackendManagedCredentialAccess;

  /// An empty slot request grants no startup capture or managed operations.
  bool get hasBackendManagedCredentialAccess =>
      backendManagedCredentialSlots.any((entry) => entry.slots.isNotEmpty);

  /// Installation-level declarations, independent of executable components.
  final PreparedSettingsSchema? settingsSchema;

  /// Named-record declarations, independent of settings and executable components.
  final PreparedRecordsSchema? recordsSchema;

  /// Encodes the backend's consumesCapabilities array, copying mutable data.
  List<Map<String, Object?>> backendConsumedCapabilitiesToJson() => [
    for (final key in backendConsumedCapabilities)
      {'id': key.id.value, 'majorVersion': key.majorVersion},
  ];

  /// Encodes the backend's consumesRecordTypes array, preserving authored order.
  List<String> backendConsumedRecordTypesToJson() => [
    for (final id in backendConsumedRecordTypes) id.value,
  ];

  /// Encodes only the backend's consumesCredentialSlots array with fresh copies.
  List<Map<String, Object?>> backendConsumedCredentialSlotsToJson() => [
    for (final declaration in backendConsumedCredentialSlots)
      declaration.toJson(),
  ];

  /// Encodes only the backend's managesCredentialSlots array with fresh copies.
  List<Map<String, Object?>> backendManagedCredentialSlotsToJson() => [
    for (final declaration in backendManagedCredentialSlots)
      declaration.toJson(),
  ];
}

/// A fixed unary control on the default context of the owning backend.
final class PreparedRecordApplyHandler {
  PreparedRecordApplyHandler({
    required this.recordType,
    required this.serviceId,
    required this.method,
  }) {
    _schemaText(
      recordType.value,
      'apply recordType',
      PreparedRecordsSchema.maxIdLength,
    );
    _validateRecordService(serviceId);
    _validateRecordMethod(method);
  }

  static const maxHandlers =
      PreparedPluginInstallation.maxBackendConsumedRecordTypes;
  static const maxServiceIdLength = 256;
  static const maxMethodLength = 128;

  final RecordTypeId recordType;
  final String serviceId;
  final String method;

  /// The only argument sent is a record ID, so each route must identify one type.
  static List<PreparedRecordApplyHandler> snapshot(
    Iterable<PreparedRecordApplyHandler> handlers,
  ) {
    final result = List<PreparedRecordApplyHandler>.unmodifiable(
      handlers.take(maxHandlers + 1),
    );
    if (result.length > maxHandlers) {
      throw const FormatException('Too many record apply handlers.');
    }
    final types = <RecordTypeId>{};
    final routes = <(String, String)>{};
    for (final handler in result) {
      if (!types.add(handler.recordType) ||
          !routes.add((handler.serviceId, handler.method))) {
        throw const FormatException('Duplicate record apply type or route.');
      }
    }
    return result;
  }
}

void _validateRecordService(String service) {
  _schemaText(
    service,
    'record service',
    PreparedRecordApplyHandler.maxServiceIdLength,
  );
  adeleValidateServiceId(service);
  if (service == backendHostRawServiceId) {
    throw const FormatException(
      'Record operations require a dedicated service.',
    );
  }
}

final _recordMethodId = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

void _validateRecordMethod(String method) {
  // Backends handle the shared host's shutdown method before service routing.
  if (method.length > PreparedRecordApplyHandler.maxMethodLength ||
      !_recordMethodId.hasMatch(method) ||
      method == 'shutdown') {
    throw const FormatException('Invalid record service method.');
  }
}

/// Backend-only slot selection for one exact record type. The enclosing
/// declaration determines the required slot kind and requested authority.
final class PreparedBackendCredentialSlots {
  PreparedBackendCredentialSlots({
    required RecordTypeId recordType,
    required Iterable<RecordCredentialSlotId> slots,
  }) : this._(
         recordType: recordType,
         slots: slots,
         label: 'credential slot declaration',
       );

  PreparedBackendCredentialSlots._({
    required this.recordType,
    required Iterable<RecordCredentialSlotId> slots,
    required String label,
  }) : slots = List.unmodifiable(
         slots.take(PreparedRecordsSchema.maxCredentialSlots + 1),
       ) {
    _schemaText(
      recordType.value,
      '$label.recordType',
      PreparedRecordsSchema.maxIdLength,
    );
    if (this.slots.length > PreparedRecordsSchema.maxCredentialSlots) {
      throw FormatException(
        '$label.slots must not exceed '
        '${PreparedRecordsSchema.maxCredentialSlots} entries.',
      );
    }
    if (this.slots.toSet().length != this.slots.length) {
      throw FormatException('$label.slots must not contain duplicates.');
    }
  }

  final RecordTypeId recordType;
  final List<RecordCredentialSlotId> slots;

  Map<String, Object?> toJson() => {
    'recordType': recordType.value,
    'slots': [for (final slot in slots) slot.value],
  };
}

/// Validated declarative settings captured without executing plugin code.
final class PreparedSettingsSchema {
  PreparedSettingsSchema._({
    required this.artifactUri,
    required Iterable<SettingDefinition<Object>> definitions,
  }) : definitions = SettingsCatalog(definitions).definitions;

  static const schemaVersion = 1;
  static const maxBytes = 1024 * 1024;
  static const maxDefinitions = 256;
  static const maxEnumOptions = 128;
  static const maxIdLength = 256;
  static const maxLabelLength = 160;
  static const maxDescriptionLength = 4096;

  final Uri artifactUri;

  /// Immutable definitions in setting-ID order; owners derive from PluginId.
  final List<SettingDefinition<Object>> definitions;
}

/// Validated named-record declarations captured without executing plugin code.
final class PreparedRecordsSchema {
  PreparedRecordsSchema._({
    required this.artifactUri,
    required Iterable<RecordTypeDefinition> definitions,
  }) : definitions = RecordCatalog(definitions).definitions;

  static const schemaVersion = 1;
  static const maxBytes = 1024 * 1024;
  static const maxRecordTypes = 256;
  static const maxFields = 128;
  static const maxCredentialSlots = 128;
  static const maxEnumOptions = 128;
  static const maxIdLength = 256;
  static const maxLabelLength = 160;
  static const maxDescriptionLength = 4096;

  final Uri artifactUri;

  /// Immutable definitions in type-ID order; field order remains authored order.
  final List<RecordTypeDefinition> definitions;
}

/// Prepared locations and descriptors, without reading or decoding bytecode.
final class PreparedFrontendComponent {
  PreparedFrontendComponent({
    required this.artifactUri,
    required List<PreparedPresentationDescriptor> presentations,
    List<PreparedFrontendExtension> extensions = const [],
  }) : presentations = List.unmodifiable(presentations),
       extensions = List.unmodifiable(extensions);

  final Uri artifactUri;
  final List<PreparedPresentationDescriptor> presentations;
  final List<PreparedFrontendExtension> extensions;

  void _validateSettingsExtensions(
    PluginId owner,
    PreparedRecordsSchema? recordsSchema,
    List<PreparedRecordApplyHandler> applyHandlers,
  ) {
    void validate(String role, Iterable<ExtensionId> ids) {
      final seen = <ExtensionId>{};
      for (final id in ids) {
        if (!isOwnedRecordExtension(id, owner)) {
          throw FormatException(
            '$role $id must be directly within owner $owner.',
          );
        }
        if (!seen.add(id)) throw FormatException('Duplicate $role: $id.');
      }
    }

    validate(
      'settings field editor',
      presentations.whereType<PreparedSettingsFieldEditorPresentation>().map(
        (e) => e.extensionId,
      ),
    );
    validate(
      'settings form behavior',
      extensions.whereType<PreparedSettingsFormBehaviorExtension>().map(
        (e) => e.extensionId,
      ),
    );
    for (final accessory
        in presentations.whereType<PreparedSessionAccessoryPresentation>()) {
      _validateOwnedRecordTypes(
        accessory.observesRecordTypes,
        'sessionAccessory.observesRecordTypes',
        owner,
        recordsSchema,
      );
    }
    final credentials = presentations
        .whereType<PreparedSettingsCredentialPresentation>();
    if (credentials.isEmpty) return;
    validate(
      'settings credential presentation',
      credentials.map((e) => e.extensionId),
    );
    // RecordCatalog has already rejected reuse of a reference by another slot.
    final referenced = {
      for (final type
          in recordsSchema?.definitions ?? const <RecordTypeDefinition>[])
        if (type.owner == owner)
          for (final slot in type.credentialSlots) ?slot.presentation,
    };
    final services = {for (final handler in applyHandlers) handler.serviceId};
    for (final descriptor in credentials) {
      if (!referenced.contains(descriptor.extensionId)) {
        throw const FormatException(
          'Credential presentation requires an exact owned slot reference.',
        );
      }
      // Calls carry only the record ID. The service must identify one type/slot,
      // even when two presentations request disjoint methods on that service.
      if (!services.add(descriptor.service)) {
        throw const FormatException(
          'Credential presentation requires a dedicated service.',
        );
      }
    }
  }
}

/// Data-only behavioral extension metadata, separate from presentation roles.
sealed class PreparedFrontendExtension {
  const PreparedFrontendExtension();

  Map<String, Object?> toJson();
}

/// A synchronous, data-only form operation. It has no capability grants.
final class PreparedSettingsFormBehaviorExtension
    extends PreparedFrontendExtension {
  PreparedSettingsFormBehaviorExtension({
    required this.extensionId,
    required this.library,
    required this.entrypoint,
  }) {
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
  }

  final ExtensionId extensionId;
  final String library;
  final String entrypoint;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'settingsFormBehavior',
    'extensionId': extensionId.value,
    'library': library,
    'entrypoint': entrypoint,
  };
}

final class PreparedCommandExtension extends PreparedFrontendExtension {
  PreparedCommandExtension({
    required this.extensionId,
    required this.commandId,
    required this.label,
    required this.library,
    required this.entrypoint,
  }) {
    CommandContribution.validateLabel(label);
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
  }

  final ExtensionId extensionId;
  final CommandId commandId;
  final String label;
  final String library;
  final String entrypoint;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'command',
    'extensionId': extensionId.value,
    'commandId': commandId.value,
    'label': label,
    'library': library,
    'entrypoint': entrypoint,
  };
}

/// A finite Command requiring a selected Session, not arbitrary host context.
final class PreparedSessionCommandExtension extends PreparedFrontendExtension {
  PreparedSessionCommandExtension({
    required this.extensionId,
    required this.commandId,
    required this.label,
    required this.library,
    required this.entrypoint,
    Iterable<String> backendServices = const [],
    this.clipboardWrite = false,
    this.feedback = false,
  }) : backendServices = List.unmodifiable(backendServices) {
    CommandContribution.validateLabel(label);
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
    final seen = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
  }

  final ExtensionId extensionId;
  final CommandId commandId;
  final String label;
  final String library;
  final String entrypoint;

  /// Explicit service allowlist for the exact owning backend, not a selector.
  final List<String> backendServices;

  /// Narrow native operations, available only during an admitted invocation.
  final bool clipboardWrite;
  final bool feedback;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'sessionCommand',
    'extensionId': extensionId.value,
    'commandId': commandId.value,
    'label': label,
    'library': library,
    'entrypoint': entrypoint,
    'backendServices': [...backendServices],
    if (clipboardWrite) 'clipboardWrite': true,
    if (feedback) 'feedback': true,
  };
}

/// Names an existing console creation action without a separate operation.
final class PreparedConsoleActionCommandExtension
    extends PreparedFrontendExtension {
  PreparedConsoleActionCommandExtension({
    required this.extensionId,
    required this.commandId,
    required this.consoleExtensionId,
    required this.actionId,
  }) {
    _consoleActionId(actionId, 'actionId');
  }

  final ExtensionId extensionId;
  final CommandId commandId;
  final ExtensionId consoleExtensionId;
  final String actionId;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'consoleActionCommand',
    'extensionId': extensionId.value,
    'commandId': commandId.value,
    'consoleExtensionId': consoleExtensionId.value,
    'actionId': actionId,
  };
}

/// Names an existing Main Content input action without a separate operation.
final class PreparedMainContentActionCommandExtension
    extends PreparedFrontendExtension {
  PreparedMainContentActionCommandExtension({
    required this.extensionId,
    required this.commandId,
    required this.mainContentExtensionId,
    required this.actionId,
  }) {
    _text(actionId, 'actionId');
  }

  final ExtensionId extensionId;
  final CommandId commandId;
  final ExtensionId mainContentExtensionId;
  final String actionId;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'mainContentActionCommand',
    'extensionId': extensionId.value,
    'commandId': commandId.value,
    'mainContentExtensionId': mainContentExtensionId.value,
    'actionId': actionId,
  };
}

/// Host operation on one opted-in sibling, with no interpreted entrypoint.
final class PreparedMainContentVisibilityCommandExtension
    extends PreparedFrontendExtension {
  PreparedMainContentVisibilityCommandExtension({
    required this.extensionId,
    required this.commandId,
    required this.label,
    required this.mainContentExtensionId,
  }) {
    CommandContribution.validateLabel(label);
  }

  final ExtensionId extensionId;
  final CommandId commandId;
  final String label;
  final ExtensionId mainContentExtensionId;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'mainContentVisibilityCommand',
    'extensionId': extensionId.value,
    'commandId': commandId.value,
    'label': label,
    'mainContentExtensionId': mainContentExtensionId.value,
  };
}

final class PreparedProjectSelectorExtension extends PreparedFrontendExtension {
  const PreparedProjectSelectorExtension({
    required this.extensionId,
    required this.projectProviderId,
    required this.displayName,
    required this.library,
    required this.entrypoint,
  });

  final ExtensionId extensionId;

  /// Always resolved from this selector's exact owning backend installation.
  final ProviderId projectProviderId;
  final String displayName;
  final String library;
  final String entrypoint;

  @override
  Map<String, Object?> toJson() => {
    'kind': 'projectSelector',
    'extensionId': extensionId.value,
    'projectProviderId': projectProviderId.value,
    'displayName': displayName,
    'library': library,
    'entrypoint': entrypoint,
  };
}

sealed class PreparedPresentationDescriptor {
  const PreparedPresentationDescriptor({required this.library});

  final String library;
}

enum PreparedStrategyAffinity { independent, owningBackend }

/// Observation of one capability/service, and unary invocation of a unique
/// registration explicitly associated with that observed registration.
final class PreparedAssociatedCapabilityAccess {
  PreparedAssociatedCapabilityAccess({
    required this.capability,
    required this.serviceId,
    required this.associatedCapability,
    required this.associatedServiceId,
  }) {
    for (final (key, service) in [
      (capability, serviceId),
      (associatedCapability, associatedServiceId),
    ]) {
      if (key.id.value.length > 256 || service.length > 256) {
        throw const FormatException('Associated access identity is too long.');
      }
      adeleValidateServiceId(service);
    }
    if (capability == associatedCapability) {
      throw const FormatException(
        'Associated access needs distinct capabilities.',
      );
    }
  }

  final CapabilityKey capability;
  final String serviceId;
  final CapabilityKey associatedCapability;
  final String associatedServiceId;

  Map<String, Object?> toJson() => {
    'observe': {
      'id': capability.id.value,
      'majorVersion': capability.majorVersion,
      'serviceId': serviceId,
    },
    'invokeAssociated': {
      'id': associatedCapability.id.value,
      'majorVersion': associatedCapability.majorVersion,
      'serviceId': associatedServiceId,
    },
  };
}

/// One record field draft. No ambient backend, Session or Capability channel.
final class PreparedSettingsFieldEditorPresentation
    extends PreparedPresentationDescriptor {
  PreparedSettingsFieldEditorPresentation({
    required this.extensionId,
    required super.library,
    required this.entrypoint,
    Iterable<PreparedAssociatedCapabilityAccess> associatedAccess = const [],
  }) : associatedAccess = List.unmodifiable(associatedAccess) {
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
    final pairs = {
      for (final grant in this.associatedAccess)
        (
          grant.capability,
          grant.serviceId,
          grant.associatedCapability,
          grant.associatedServiceId,
        ),
    };
    if (pairs.length != this.associatedAccess.length ||
        pairs.length > maxAssociatedAccess) {
      throw const FormatException(
        'Too many or duplicate associated access declarations.',
      );
    }
  }

  static const int maxAssociatedAccess = 8;
  final ExtensionId extensionId;
  final String entrypoint;
  final List<PreparedAssociatedCapabilityAccess> associatedAccess;

  Map<String, Object?> toJson() => {
    'role': 'settingsFieldEditor',
    'extensionId': extensionId.value,
    'library': library,
    'entrypoint': entrypoint,
    if (associatedAccess.isNotEmpty)
      'associatedAccess': [
        for (final grant in associatedAccess) grant.toJson(),
      ],
  };
}

/// Data-only access request for the exact saved-record slot that references it.
final class PreparedSettingsCredentialPresentation
    extends PreparedPresentationDescriptor {
  PreparedSettingsCredentialPresentation({
    required this.extensionId,
    required super.library,
    required this.entrypoint,
    required this.service,
    required Iterable<String> unary,
    required Iterable<String> stream,
    Iterable<String> mutating = const [],
  }) : unary = List.unmodifiable(unary.take(maxMethods + 1)),
       stream = List.unmodifiable(stream.take(maxMethods + 1)),
       mutating = List.unmodifiable(mutating.take(maxMethods + 1)) {
    _schemaText(
      extensionId.value,
      'extensionId',
      RecordCredentialSlotDefinition.maxPresentationIdLength,
    );
    _library(_schemaText(library, 'library', 1024), 'library');
    _entrypoint(_schemaText(entrypoint, 'entrypoint', 128), 'entrypoint');
    _validateRecordService(service);
    if (this.unary.length > maxMethods ||
        this.stream.length > maxMethods ||
        this.mutating.length > maxMethods) {
      throw const FormatException('Too many credential presentation methods.');
    }
    final seen = <String>{};
    for (final method in this.unary.followedBy(this.stream)) {
      _validateRecordMethod(method);
      if (!seen.add(method)) {
        throw const FormatException(
          'Credential presentation methods must be unique across unary and stream.',
        );
      }
    }
    for (final method in this.mutating) {
      if (!seen.remove(method)) {
        throw const FormatException(
          'Mutating methods must be distinct declared credential operations.',
        );
      }
    }
  }

  static const maxMethods = 16;
  final ExtensionId extensionId;
  final String entrypoint;
  final String service;
  final List<String> unary;
  final List<String> stream;
  final List<String> mutating;

  Map<String, Object?> toJson() => {
    'role': 'settingsCredentialPresentation',
    'extensionId': extensionId.value,
    'library': library,
    'entrypoint': entrypoint,
    'service': service,
    'unary': [...unary],
    'stream': [...stream],
    if (mutating.isNotEmpty) 'mutating': [...mutating],
  };
}

/// A widget at one semantic Session location. It receives no Main Content or
/// execution grants; the only optional channels are to its own installation.
final class PreparedSessionAccessoryPresentation
    extends PreparedPresentationDescriptor {
  PreparedSessionAccessoryPresentation({
    required this.extensionId,
    required this.location,
    required this.order,
    required super.library,
    required this.entrypoint,
    Iterable<String> backendServices = const [],
    Iterable<RecordTypeId> observesRecordTypes = const [],
  }) : backendServices = List.unmodifiable(backendServices),
       observesRecordTypes = _recordTypeIds(
         observesRecordTypes,
         'sessionAccessory.observesRecordTypes',
         maxObservedRecordTypes,
       ) {
    if (location != 'execution-configuration') {
      throw const FormatException('Unsupported Session accessory location.');
    }
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
    final seen = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
  }

  final ExtensionId extensionId;
  final String location;
  final int order;
  final String entrypoint;
  final List<String> backendServices;

  /// Payload-free invalidations only. Empty grants no observation.
  final List<RecordTypeId> observesRecordTypes;
  static const maxObservedRecordTypes = 128;

  Map<String, Object?> toJson() => {
    'role': 'sessionAccessory',
    'extensionId': extensionId.value,
    'location': location,
    'order': order,
    'library': library,
    'entrypoint': entrypoint,
    'backendServices': [...backendServices],
    if (observesRecordTypes.isNotEmpty)
      'observesRecordTypes': [
        for (final type in observesRecordTypes) type.value,
      ],
  };
}

final class PreparedMainContentAction {
  PreparedMainContentAction({
    required this.id,
    required this.label,
    required this.entrypoint,
  }) {
    _text(id, 'id');
    _text(label, 'label');
    if (label.length > 128) {
      throw const FormatException('label must not exceed 128 characters.');
    }
    _entrypoint(entrypoint, 'entrypoint');
  }

  final String id;
  final String label;

  /// Input presentation, not the finite operation it may request.
  final String entrypoint;
}

final class PreparedRememberedVisibility {
  PreparedRememberedVisibility({
    required this.paneId,
    required this.title,
    required this.defaultVisible,
  }) {
    _boundedAsciiId(paneId, 'paneId');
    if (title.trim().isEmpty ||
        title.length > 160 ||
        RegExp(
          r'[\x00-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]',
        ).hasMatch(title)) {
      throw const FormatException(
        'Invalid remembered Main Content pane title.',
      );
    }
  }

  final String paneId;
  final String title;
  final bool defaultVisible;
  Map<String, Object?> toJson() => {
    'paneId': paneId,
    'title': title,
    'defaultVisible': defaultVisible,
  };
}

/// One contribution declares its collection policy and presents each admitted pane
/// through the same content entrypoint in an independent runtime.
final class PreparedMainContentPresentation
    extends PreparedPresentationDescriptor {
  PreparedMainContentPresentation({
    required this.extensionId,
    required this.order,
    required super.library,
    this.initialize,
    this.rememberedVisibility,
    required this.entrypoint,
    this.sessionExecution = false,
    this.sessionFeedback = false,
    Iterable<String> backendServices = const [],
    Iterable<String> optionalBackendServices = const [],
    Iterable<CapabilityKey> capabilities = const [],
    Iterable<CapabilityKey> environmentReadCapabilities = const [],
    Iterable<CapabilityKey> environmentBufferedProcessCapabilities = const [],
    this.strategyAffinity = PreparedStrategyAffinity.independent,
    Iterable<PreparedMainContentAction> actions = const [],
    Map<String, String> operations = const {},
    this.closeOperation,
    this.exitOperation,
    this.displaySourceFileOperation,
    this.retainedData = false,
    this.nativeCodeEditor = false,
    this.richDocumentEditor = false,
    this.environmentTextFiles = false,
    this.canRequestSourceDisplay = false,
    this.canInspectSessionContent = false,
  }) : backendServices = List.unmodifiable(backendServices),
       optionalBackendServices = List.unmodifiable(optionalBackendServices),
       capabilities = List.unmodifiable(capabilities),
       environmentReadCapabilities = List.unmodifiable(
         environmentReadCapabilities,
       ),
       environmentBufferedProcessCapabilities = List.unmodifiable(
         environmentBufferedProcessCapabilities,
       ),
       actions = List.unmodifiable(actions),
       operations = Map.unmodifiable(operations) {
    _library(library, 'library');
    if ((initialize == null) == (rememberedVisibility == null)) {
      throw const FormatException(
        'Specify exactly one of initialize or rememberedVisibility.',
      );
    }
    if (initialize != null) _entrypoint(initialize, 'initialize');
    if (rememberedVisibility != null) {
      // ExtensionId already enforces the semantic public-ID grammar.
      if (extensionId.value.length > 255) {
        throw const FormatException(
          'Presentation preference owner is too long.',
        );
      }
      if (retainedData ||
          nativeCodeEditor ||
          environmentTextFiles ||
          this.actions.isNotEmpty ||
          this.operations.isNotEmpty ||
          closeOperation != null ||
          exitOperation != null ||
          displaySourceFileOperation != null) {
        throw const FormatException(
          'A remembered singleton cannot declare collection management.',
        );
      }
    }
    _entrypoint(entrypoint, 'entrypoint');
    final seen = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
    for (final service in this.optionalBackendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'optionalBackendServices must be unique and disjoint from backendServices.',
        );
      }
    }
    if (this.capabilities.toSet().length != this.capabilities.length) {
      throw const FormatException('capabilities must not contain duplicates.');
    }
    if (this.environmentReadCapabilities.toSet().length !=
        this.environmentReadCapabilities.length) {
      throw const FormatException(
        'environmentReadCapabilities must not contain duplicates.',
      );
    }
    if (this.environmentBufferedProcessCapabilities.toSet().length !=
        this.environmentBufferedProcessCapabilities.length) {
      throw const FormatException(
        'environmentBufferedProcessCapabilities must not contain duplicates.',
      );
    }
    final actionIds = <String>{};
    for (final action in this.actions) {
      if (!actionIds.add(action.id)) {
        throw const FormatException('actions must have unique ids.');
      }
    }
    for (final operation in this.operations.entries) {
      _text(operation.key, 'operations key');
      _entrypoint(operation.value, 'operations.${operation.key}');
    }
    for (final hook in {
      'closeOperation': closeOperation,
      'exitOperation': exitOperation,
      'displaySourceFileOperation': displaySourceFileOperation,
    }.entries) {
      if (hook.value == null) continue;
      _text(hook.value, hook.key);
      if (!this.operations.containsKey(hook.value)) {
        throw FormatException('${hook.key} must name a declared operation.');
      }
    }
    if (nativeCodeEditor && !retainedData) {
      throw const FormatException('nativeCodeEditor requires retainedData.');
    }
    if (environmentTextFiles && this.operations.isEmpty) {
      throw const FormatException('environmentTextFiles requires operations.');
    }
  }

  final ExtensionId extensionId;
  final int order;
  final String? initialize;
  final PreparedRememberedVisibility? rememberedVisibility;
  final String entrypoint;
  final bool sessionExecution;

  /// Optional pane-only access to the current Session's compatible feedback
  /// target. No initializers, input actions, or finite operations receive it.
  final bool sessionFeedback;
  final List<String> backendServices;

  /// Pane-only access to a captured sibling backend, without requiring readiness
  /// for presentation. Absence never selects another installation or generation.
  final List<String> optionalBackendServices;
  final List<CapabilityKey> capabilities;

  /// Pane-only contextual unary requests, separate from [capabilities].
  /// Initializers, input actions, and finite operations receive no such access.
  final List<CapabilityKey> environmentReadCapabilities;

  /// Pane-only contextual unary requests with buffered-process access, separate
  /// from both [capabilities] and [environmentReadCapabilities].
  final List<CapabilityKey> environmentBufferedProcessCapabilities;
  final PreparedStrategyAffinity strategyAffinity;
  final List<PreparedMainContentAction> actions;

  /// Finite operation keys mapped to top-level entrypoints in [library].
  final Map<String, String> operations;
  final String? closeOperation;
  final String? exitOperation;
  final String? displaySourceFileOperation;
  final bool retainedData;
  final bool nativeCodeEditor;

  /// Pane-only, presentation-owned editors from supplied Markdown. This does not
  /// grant retained ownership, file access, or editor access to finite operations.
  final bool richDocumentEditor;
  final bool environmentTextFiles;

  /// Pane-only requests through the public source-display extension point.
  /// This grants no Environment file access to the requesting contribution.
  final bool canRequestSourceDisplay;

  /// Pane-only requests to inspect content in the captured canonical Session.
  /// Independent of Session execution and all backend or Environment grants.
  final bool canInspectSessionContent;

  Map<String, Object?> toJson() => {
    'role': 'mainContent',
    'extensionId': extensionId.value,
    'order': order,
    'library': library,
    'initialize': ?initialize,
    'rememberedVisibility': ?rememberedVisibility?.toJson(),
    'entrypoint': entrypoint,
    'sessionExecution': sessionExecution,
    'sessionFeedback': sessionFeedback,
    'backendServices': [...backendServices],
    'optionalBackendServices': [...optionalBackendServices],
    'capabilities': [
      for (final key in capabilities)
        {'id': key.id.value, 'majorVersion': key.majorVersion},
    ],
    'environmentReadCapabilities': [
      for (final key in environmentReadCapabilities)
        {'id': key.id.value, 'majorVersion': key.majorVersion},
    ],
    'environmentBufferedProcessCapabilities': [
      for (final key in environmentBufferedProcessCapabilities)
        {'id': key.id.value, 'majorVersion': key.majorVersion},
    ],
    'strategyAffinity': strategyAffinity.name,
    'actions': [
      for (final action in actions)
        {
          'id': action.id,
          'label': action.label,
          'entrypoint': action.entrypoint,
        },
    ],
    'operations': {...operations},
    if (closeOperation != null) 'closeOperation': closeOperation,
    if (exitOperation != null) 'exitOperation': exitOperation,
    if (displaySourceFileOperation != null)
      'displaySourceFileOperation': displaySourceFileOperation,
    'retainedData': retainedData,
    'nativeCodeEditor': nativeCodeEditor,
    'richDocumentEditor': richDocumentEditor,
    'environmentTextFiles': environmentTextFiles,
    'canRequestSourceDisplay': canRequestSourceDisplay,
    'canInspectSessionContent': canInspectSessionContent,
  };
}

final class PreparedConsoleAction {
  PreparedConsoleAction({
    required this.id,
    required this.label,
    required this.entrypoint,
  }) {
    _consoleActionId(id, 'id');
    _text(label, 'label');
    if (label.length > 128) {
      throw const FormatException('label must not exceed 128 characters.');
    }
    _entrypoint(entrypoint, 'entrypoint');
  }

  final String id;
  final String label;
  final String entrypoint;
}

final class PreparedConsolePresentation extends PreparedPresentationDescriptor {
  PreparedConsolePresentation({
    required this.extensionId,
    required super.library,
    required this.entrypoint,
    required Iterable<PreparedConsoleAction> actions,
    this.readOnly = false,
    this.keepAlive = false,
    Iterable<String> backendServices = const [],
  }) : actions = List.unmodifiable(actions),
       backendServices = List.unmodifiable(backendServices) {
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
    final seen = <String>{};
    for (final action in this.actions) {
      if (!seen.add(action.id)) {
        throw const FormatException('actions must have unique ids.');
      }
    }
    if (readOnly && this.actions.isNotEmpty) {
      throw const FormatException(
        'Read-only console must not declare actions.',
      );
    }
    if (!readOnly && this.backendServices.isNotEmpty) {
      throw const FormatException('Console backendServices require readOnly.');
    }
    if (keepAlive && !readOnly) {
      throw const FormatException('Console keepAlive requires readOnly.');
    }
    final services = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!services.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
  }

  final ExtensionId extensionId;
  final String entrypoint;
  final List<PreparedConsoleAction> actions;
  final bool readOnly;
  final bool keepAlive;
  final List<String> backendServices;
}

final class PreparedTaskBrowserPresentation
    extends PreparedPresentationDescriptor {
  const PreparedTaskBrowserPresentation({
    required this.extensionId,
    required this.displayName,
    required super.library,
    required this.entrypoint,
  });

  final ExtensionId extensionId;
  final String displayName;
  final String entrypoint;
}

/// Read-only Session content presentation with an explicit supporting-service
/// allowlist, not a Session strategy or execution grant.
final class PreparedSessionContentInspection
    extends PreparedPresentationDescriptor {
  PreparedSessionContentInspection({
    required this.extensionId,
    required this.contentKind,
    required super.library,
    required this.entrypoint,
    Iterable<String> backendServices = const [],
  }) : backendServices = List.unmodifiable(backendServices) {
    if (contentKind.length > maxContentKindLength) {
      throw const FormatException(
        'contentKind must not exceed 128 ASCII characters.',
      );
    }
    try {
      validateAdelePublicId(contentKind, label: 'contentKind');
    } on FormatException {
      throw const FormatException(
        'contentKind must be a lowercase reverse-domain ASCII identifier.',
      );
    }
    _library(library, 'library');
    _entrypoint(entrypoint, 'entrypoint');
    final seen = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
  }

  static const maxContentKindLength = 128;

  final ExtensionId extensionId;
  final String contentKind;
  final String entrypoint;
  final List<String> backendServices;

  Map<String, Object?> toJson() => {
    'role': 'sessionContentInspection',
    'extensionId': extensionId.value,
    'contentKind': contentKind,
    'library': library,
    'entrypoint': entrypoint,
    'backendServices': [...backendServices],
  };
}

final class PreparedToolActivityPresentation
    extends PreparedPresentationDescriptor {
  PreparedToolActivityPresentation({
    required this.toolId,
    required this.inspectionExtensionId,
    required this.compactExtensionId,
    required this.inspectionEntrypoint,
    required this.compactEntrypoint,
    required super.library,
    Iterable<String> backendServices = const [],
    Iterable<ExtensionId> consoleExtensions = const [],
  }) : backendServices = List.unmodifiable(backendServices),
       consoleExtensions = List.unmodifiable(consoleExtensions) {
    final seen = <String>{};
    for (final service in this.backendServices) {
      adeleValidateServiceId(service);
      if (!seen.add(service)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
    }
    if (this.consoleExtensions.toSet().length !=
        this.consoleExtensions.length) {
      throw const FormatException(
        'consoleExtensions must not contain duplicates.',
      );
    }
  }

  final ToolId toolId;
  final ExtensionId inspectionExtensionId;
  final ExtensionId compactExtensionId;
  final String inspectionEntrypoint;
  final String compactEntrypoint;

  /// Available only to rich Inspection, never compact presentation.
  final List<String> backendServices;
  final List<ExtensionId> consoleExtensions;
}

final class PreparedModelNativeActivityPresentation
    extends PreparedPresentationDescriptor {
  const PreparedModelNativeActivityPresentation({
    required this.presentationKind,
    required this.inspectionExtensionId,
    required this.compactExtensionId,
    required this.inspectionEntrypoint,
    required this.compactEntrypoint,
    required super.library,
  });

  final String presentationKind;
  final ExtensionId inspectionExtensionId;
  final ExtensionId compactExtensionId;
  final String inspectionEntrypoint;
  final String compactEntrypoint;
}

enum PreparedPluginComponent { backend, frontend }

/// An installation, component, or declaration failure. Healthy siblings remain usable.
final class PreparedPluginCatalogIssue {
  const PreparedPluginCatalogIssue({
    required this.installationDirectory,
    required this.message,
    this.pluginId,
    this.component,
    this.isSettingsSchemaIssue = false,
    this.isRecordsSchemaIssue = false,
    this.isAuthorizationPolicyIssue = false,
    this.isRunModelPreferenceSourceIssue = false,
  });

  final Directory installationDirectory;
  final String message;
  final PluginId? pluginId;

  /// Null for installation-wide failures or a declaration schema failure.
  final PreparedPluginComponent? component;

  /// True only when an installation's whole settings schema was rejected.
  /// The installation and its healthy executable components remain discoverable.
  final bool isSettingsSchemaIssue;

  /// True only when an installation's whole records schema was rejected.
  /// Settings and healthy executable components remain discoverable.
  final bool isRecordsSchemaIssue;

  /// A policy declaration is malformed, its backend is unavailable, or its
  /// installation was excluded. Consumers must not treat this as zero policies.
  final bool isAuthorizationPolicyIssue;

  /// A Run model-preference declaration is malformed, its backend is
  /// unavailable, or its installation was excluded.
  final bool isRunModelPreferenceSourceIssue;

  @override
  String toString() => '${installationDirectory.path}: $message';
}

/// Reads prepared installation manifests, never the source adele_plugin.yaml.
final class PreparedPluginCatalog {
  PreparedPluginCatalog._({
    required List<PreparedPluginInstallation> installations,
    required List<PreparedPluginCatalogIssue> issues,
  }) : installations = List.unmodifiable(installations),
       issues = List.unmodifiable(issues);

  final List<PreparedPluginInstallation> installations;
  final List<PreparedPluginCatalogIssue> issues;

  /// Aggregates declarations in setting-ID order without activating plugins.
  ///
  /// Cross-installation collisions throw [DuplicateSettingId], including nested
  /// owner namespaces. Discovery never selects a winner or loses healthy code.
  SettingsCatalog get settings => SettingsCatalog([
    for (final installation in installations)
      ...?installation.settingsSchema?.definitions,
  ]);

  /// Aggregates record declarations without starting plugins or reading values.
  /// Duplicate types and inconsistent collection labels fail explicitly.
  RecordCatalog get records => RecordCatalog([
    for (final installation in installations)
      ...?installation.recordsSchema?.definitions,
  ]);

  /// Empty/unconfigured and missing roots are empty catalogs. Root I/O failures
  /// propagate; individual malformed installations are reported in [issues].
  static Future<PreparedPluginCatalog> discover(String rootPath) async {
    final installations = <PreparedPluginInstallation>[];
    final issues = <PreparedPluginCatalogIssue>[];
    final identities = <PluginId, List<Directory>>{};
    final authorizationPolicyDirectories = <String>{};
    final runModelPreferenceDirectories = <String>{};
    final root = Directory(rootPath).absolute;
    List<FileSystemEntity> children = [];
    if (rootPath.isNotEmpty) {
      try {
        // Unlike exists/stat, listing preserves permission and other I/O errors.
        children = await root.list(followLinks: false).toList();
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        final missing = code == 2 || (Platform.isWindows && code == 3);
        if (!missing ||
            await FileSystemEntity.type(root.path, followLinks: false) !=
                FileSystemEntityType.notFound) {
          rethrow;
        }
      }
    }
    children.sort((left, right) => left.path.compareTo(right.path));
    for (final child in children) {
      if (child is! Directory && child is! Link) continue;
      final directory = Directory(child.path);
      PluginId? id;
      try {
        if (child is Link) {
          throw const FormatException('Installation must not be a symlink.');
        }
        final resolvedDirectory = Directory(
          await directory.resolveSymbolicLinks(),
        );
        final manifest = File.fromUri(
          resolvedDirectory.uri.resolve('adele_plugin.installation.json'),
        );
        final manifestUri = await _confinedFile(manifest, resolvedDirectory);
        final decoded = _decodeInstallation(
          await File.fromUri(manifestUri).readAsString(),
        );
        // Preserve fail-closed evidence even if identity/envelope validation or
        // duplicate exclusion prevents this installation from being retained.
        if (decoded is Map<String, Object?> &&
            decoded.containsKey('runModelPreferenceSource')) {
          runModelPreferenceDirectories.add(directory.path);
        }
        if (decoded is Map<String, Object?> &&
            decoded.containsKey('authorizationPolicies')) {
          final declarations = decoded['authorizationPolicies'];
          if (declarations is! List<Object?> || declarations.isNotEmpty) {
            authorizationPolicyDirectories.add(directory.path);
          }
        }
        // Reserve a readable, valid identity before validating the rest, so a
        // malformed duplicate cannot let another installation win by ordering.
        if (decoded case {'metadata': {'id': final String value}}) {
          id = PluginId(value);
          identities.putIfAbsent(id, () => []).add(directory);
        }
        final document = _object(decoded, 'manifest', {
          'manifestVersion',
          'metadata',
          'components',
          'settingsSchema',
          'recordsSchema',
          'authorizationPolicies',
          'runModelPreferenceSource',
        });
        if (document['manifestVersion'] is! int ||
            document['manifestVersion'] != 1) {
          throw const FormatException('manifestVersion must be integer 1.');
        }
        final metadata = _object(document['metadata'], 'metadata', {
          'id',
          'version',
          'displayName',
          'description',
        });
        final pluginMetadata = PluginMetadata(
          id: id ?? PluginId(_text(metadata['id'], 'metadata.id')),
          version: _text(metadata['version'], 'metadata.version'),
          displayName: _text(metadata['displayName'], 'metadata.displayName'),
          description: metadata.containsKey('description')
              ? _text(
                  metadata['description'],
                  'metadata.description',
                  blank: true,
                )
              : null,
        );
        final components = _object(document['components'], 'components', {
          'backend',
          'frontend',
        });
        Uri? backendArtifactUri;
        List<CapabilityKey> backendConsumedCapabilities = const [];
        List<RecordTypeId> backendConsumedRecordTypes = const [];
        List<PreparedRecordApplyHandler> backendRecordApplyHandlers = const [];
        List<PreparedBackendCredentialSlots> backendConsumedCredentialSlots =
            const [];
        List<PreparedBackendCredentialSlots> backendManagedCredentialSlots =
            const [];
        PreparedFrontendComponent? frontend;
        PreparedSettingsSchema? settingsSchema;
        PreparedRecordsSchema? recordsSchema;
        ExtensionId? runModelPreferenceSource;
        if (document.containsKey('runModelPreferenceSource')) {
          try {
            runModelPreferenceSource = _runModelPreferenceSource(
              document['runModelPreferenceSource'],
            );
            if (!components.containsKey('backend')) {
              throw const FormatException(
                'runModelPreferenceSource requires a backend component.',
              );
            }
          } on FormatException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isRunModelPreferenceSourceIssue: true,
                message: error.message,
              ),
            );
          }
        }
        List<ExtensionId> authorizationPolicies = const [];
        Map<int, Object?> policySettingReferences = const {};
        if (document.containsKey('authorizationPolicies')) {
          try {
            final declarations = document['authorizationPolicies'];
            if (declarations is! List<Object?>) {
              throw const FormatException(
                'authorizationPolicies must be an array.',
              );
            }
            final ids = <ExtensionId>[];
            final references = <int, Object?>{};
            for (var index = 0; index < declarations.length; index++) {
              final label = 'authorizationPolicies[$index]';
              final declaration = _object(declarations[index], label, {
                'extensionId',
                'enabledSettingId',
              });
              try {
                ids.add(
                  ExtensionId(
                    _text(declaration['extensionId'], '$label.extensionId'),
                  ),
                );
              } on FormatException catch (error) {
                throw FormatException('$label.extensionId: ${error.message}');
              }
              if (declaration.containsKey('enabledSettingId')) {
                references[index] = declaration['enabledSettingId'];
              }
            }
            // Reserve installed identities before resolving setting references.
            authorizationPolicies = _authorizationPolicyIds(ids);
            policySettingReferences = references;
            if (authorizationPolicies.isNotEmpty &&
                !components.containsKey('backend')) {
              throw const FormatException(
                'authorizationPolicies requires a backend component.',
              );
            }
          } on FormatException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isAuthorizationPolicyIssue: true,
                message: error.message,
              ),
            );
          }
        }
        if (document.containsKey('settingsSchema')) {
          try {
            settingsSchema = await _settingsSchema(
              document['settingsSchema'],
              resolvedDirectory,
              pluginMetadata.id,
            );
          } on FormatException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isSettingsSchemaIssue: true,
                message: 'Invalid settings schema: ${error.message}',
              ),
            );
          } on FileSystemException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isSettingsSchemaIssue: true,
                message: 'Unable to read settings schema: $error',
              ),
            );
          }
        }
        final policyEnabledSettings = <ExtensionId, SettingId>{};
        if (policySettingReferences.isNotEmpty) {
          final booleanSettings = _ownedBooleanSettingIds(
            pluginMetadata.id,
            settingsSchema,
          );
          for (final reference in policySettingReferences.entries) {
            final label =
                'authorizationPolicies[${reference.key}].enabledSettingId';
            try {
              final setting = SettingId(
                _schemaText(
                  reference.value,
                  label,
                  PreparedSettingsSchema.maxIdLength,
                ),
              );
              _validatePolicySetting(setting, booleanSettings);
              policyEnabledSettings[authorizationPolicies[reference.key]] =
                  setting;
            } on FormatException catch (error) {
              issues.add(
                PreparedPluginCatalogIssue(
                  installationDirectory: directory,
                  pluginId: id,
                  isAuthorizationPolicyIssue: true,
                  message: '$label: ${error.message}',
                ),
              );
            }
          }
        }
        // Unconditional expectations always need a backend. Conditional ones
        // may legitimately be disabled; only the startup snapshot decides that.
        final requiresPolicyBackend =
            authorizationPolicies.length != policyEnabledSettings.length;
        if (document.containsKey('recordsSchema')) {
          try {
            recordsSchema = await _recordsSchema(
              document['recordsSchema'],
              resolvedDirectory,
              pluginMetadata.id,
            );
          } on FormatException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isRecordsSchemaIssue: true,
                message: 'Invalid records schema: ${error.message}',
              ),
            );
          } on FileSystemException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                isRecordsSchemaIssue: true,
                message: 'Unable to read records schema: $error',
              ),
            );
          }
        }
        for (final component in PreparedPluginComponent.values) {
          if (!components.containsKey(component.name)) continue;
          try {
            switch (component) {
              case PreparedPluginComponent.backend:
                final backend =
                    _object(components['backend'], 'components.backend', {
                      'artifact',
                      'consumesCapabilities',
                      'consumesRecordTypes',
                      'appliesRecordTypes',
                      _credentialSlotField(RecordCredentialKind.secretText),
                      _credentialSlotField(RecordCredentialKind.managed),
                    });
                final consumedCapabilities = _backendConsumedCapabilityKeys(
                  _capabilityKeys(
                    backend.containsKey('consumesCapabilities')
                        ? backend['consumesCapabilities']
                        : const <Object?>[],
                    'backend.consumesCapabilities',
                    maxEntries: PreparedPluginInstallation
                        .maxBackendConsumedCapabilities,
                  ),
                );
                final consumedRecordTypes = _backendConsumedRecordTypeIds(
                  _recordTypeEntries(backend, 'consumesRecordTypes', 'backend'),
                  owner: pluginMetadata.id,
                  schema: recordsSchema,
                );
                List<PreparedBackendCredentialSlots> slotsFor(
                  RecordCredentialKind kind,
                ) {
                  final field = _credentialSlotField(kind);
                  if (!backend.containsKey(field)) return const [];
                  final slots = _backendCredentialSlots(
                    backend[field],
                    'backend.$field',
                  );
                  _validateBackendCredentialSlots(
                    slots,
                    kind: kind,
                    owner: pluginMetadata.id,
                    schema: recordsSchema,
                    consumedRecordTypes: consumedRecordTypes,
                  );
                  return slots;
                }
                final consumedCredentialSlots = slotsFor(
                  RecordCredentialKind.secretText,
                );
                final managedCredentialSlots = slotsFor(
                  RecordCredentialKind.managed,
                );
                final applyHandlers = backend.containsKey('appliesRecordTypes')
                    ? _recordApplyHandlers(backend['appliesRecordTypes'])
                    : const <PreparedRecordApplyHandler>[];
                _validateApplyConsumption(applyHandlers, consumedRecordTypes);
                backendArtifactUri = await _artifact(
                  backend['artifact'],
                  'backend.artifact',
                  resolvedDirectory,
                );
                backendConsumedCapabilities = consumedCapabilities;
                backendConsumedRecordTypes = consumedRecordTypes;
                backendRecordApplyHandlers = applyHandlers;
                backendConsumedCredentialSlots = consumedCredentialSlots;
                backendManagedCredentialSlots = managedCredentialSlots;
              case PreparedPluginComponent.frontend:
                frontend = await _frontend(
                  components['frontend'],
                  resolvedDirectory,
                  pluginMetadata.id,
                  recordsSchema,
                  backendRecordApplyHandlers,
                );
            }
          } on FormatException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                component: component,
                isAuthorizationPolicyIssue:
                    component == PreparedPluginComponent.backend &&
                    requiresPolicyBackend,
                isRunModelPreferenceSourceIssue:
                    component == PreparedPluginComponent.backend &&
                    runModelPreferenceSource != null,
                message: error.message,
              ),
            );
          } on FileSystemException catch (error) {
            issues.add(
              PreparedPluginCatalogIssue(
                installationDirectory: directory,
                pluginId: id,
                component: component,
                isAuthorizationPolicyIssue:
                    component == PreparedPluginComponent.backend &&
                    requiresPolicyBackend,
                isRunModelPreferenceSourceIssue:
                    component == PreparedPluginComponent.backend &&
                    runModelPreferenceSource != null,
                message: 'Unable to read ${component.name} component: $error',
              ),
            );
          }
        }
        installations.add(
          PreparedPluginInstallation._(
            metadata: pluginMetadata,
            installationDirectory: directory,
            backendArtifactUri: backendArtifactUri,
            backendConsumedCapabilities: backendConsumedCapabilities,
            backendConsumedRecordTypes: backendConsumedRecordTypes,
            backendRecordApplyHandlers: backendRecordApplyHandlers,
            backendConsumedCredentialSlots: backendConsumedCredentialSlots,
            backendManagedCredentialSlots: backendManagedCredentialSlots,
            authorizationPolicies: authorizationPolicies,
            authorizationPolicyEnabledSettings: policyEnabledSettings,
            runModelPreferenceSource: runModelPreferenceSource,
            allowUnavailableExpectations: true,
            frontend: frontend,
            settingsSchema: settingsSchema,
            recordsSchema: recordsSchema,
          ),
        );
      } on FormatException catch (error) {
        issues.add(
          PreparedPluginCatalogIssue(
            installationDirectory: directory,
            pluginId: id,
            isAuthorizationPolicyIssue: authorizationPolicyDirectories.contains(
              directory.path,
            ),
            isRunModelPreferenceSourceIssue: runModelPreferenceDirectories
                .contains(directory.path),
            message: error.message,
          ),
        );
      } on FileSystemException catch (error) {
        issues.add(
          PreparedPluginCatalogIssue(
            installationDirectory: directory,
            pluginId: id,
            isAuthorizationPolicyIssue: authorizationPolicyDirectories.contains(
              directory.path,
            ),
            isRunModelPreferenceSourceIssue: runModelPreferenceDirectories
                .contains(directory.path),
            message: 'Unable to read installation: $error',
          ),
        );
      }
    }
    for (final entry in identities.entries) {
      if (entry.value.length < 2) continue;
      installations.removeWhere((item) => item.metadata.id == entry.key);
      for (final directory in entry.value) {
        issues.add(
          PreparedPluginCatalogIssue(
            installationDirectory: directory,
            pluginId: entry.key,
            isAuthorizationPolicyIssue: authorizationPolicyDirectories.contains(
              directory.path,
            ),
            isRunModelPreferenceSourceIssue: runModelPreferenceDirectories
                .contains(directory.path),
            message:
                'Duplicate PluginId ${entry.key}: '
                '${entry.value.map((item) => item.path).join(', ')}. '
                'All conflicting installations are excluded.',
          ),
        );
      }
    }
    // Do not deduplicate by extension ID or discard either owner's records.
    final preferenceOwners = <ExtensionId, List<PreparedPluginInstallation>>{};
    for (final installation in installations) {
      if (installation.runModelPreferenceSource case final source?) {
        preferenceOwners.putIfAbsent(source, () => []).add(installation);
      }
    }
    for (final entry in preferenceOwners.entries) {
      if (entry.value.length < 2) continue;
      for (final owner in entry.value) {
        issues.add(
          PreparedPluginCatalogIssue(
            installationDirectory: owner.installationDirectory,
            pluginId: owner.metadata.id,
            isRunModelPreferenceSourceIssue: true,
            message:
                'Duplicate runModelPreferenceSource.extensionId: ${entry.key}.',
          ),
        );
      }
    }
    return PreparedPluginCatalog._(
      installations: installations,
      issues: issues,
    );
  }
}

enum _InvalidPreferenceSource { duplicateMember }

Object? _decodeInstallation(String text) {
  // jsonDecode revives properties before their containing map collapses repeated
  // names. Detect a repeated singleton declaration, discounting visible nested
  // names (e.g. frontend operation keys). Within the strict one-field source
  // object a repeated ID before a final string ID gives adjacent ID callbacks.
  // A sibling descriptor's ID is followed by its own container's callback.
  var sourceMembers = 0;
  var consecutiveIds = 0;
  const field = 'runModelPreferenceSource';
  return jsonDecode(
    text,
    reviver: (key, value) {
      if (value is Map<String, Object?> && value.containsKey(field)) {
        sourceMembers--;
        if (key == null && sourceMembers != 0) {
          value[field] = _InvalidPreferenceSource.duplicateMember;
        }
      }
      if (key == field) {
        sourceMembers++;
        if (consecutiveIds > 1 && value is Map<String, Object?>) {
          value = _InvalidPreferenceSource.duplicateMember;
        }
      }
      consecutiveIds = key == 'extensionId' ? consecutiveIds + 1 : 0;
      return value;
    },
  );
}

ExtensionId _runModelPreferenceSource(Object? value) {
  const field = 'runModelPreferenceSource';
  if (value == _InvalidPreferenceSource.duplicateMember) {
    throw const FormatException('Duplicate $field declaration or extensionId.');
  }
  final source = _object(value, field, {'extensionId'});
  final id = _text(source['extensionId'], '$field.extensionId');
  try {
    return ExtensionId(id);
  } on FormatException {
    throw const FormatException('Invalid $field.extensionId.');
  }
}

List<ExtensionId> _authorizationPolicyIds(Iterable<ExtensionId> ids) {
  final result = List<ExtensionId>.unmodifiable(ids);
  if (result.toSet().length != result.length) {
    throw const FormatException(
      'authorizationPolicies must not contain duplicate extensionId values.',
    );
  }
  return result;
}

Set<SettingId> _ownedBooleanSettingIds(
  PluginId owner,
  PreparedSettingsSchema? schema,
) => {
  for (final definition
      in schema?.definitions ?? const <SettingDefinition<Object>>[])
    if (definition.owner.value == owner.value &&
        definition.type is BooleanSettingType)
      definition.id,
};

void _validatePolicySetting(SettingId id, Set<SettingId> booleanSettings) {
  if (!booleanSettings.contains(id)) {
    throw FormatException(
      'enabledSettingId "$id" must name a boolean setting declared by this installation.',
    );
  }
}

Future<PreparedSettingsSchema> _settingsSchema(
  Object? reference,
  Directory directory,
  PluginId pluginId,
) async {
  final uri = await _artifact(reference, 'settingsSchema', directory);
  final document = await _schemaDocument(
    uri,
    'settingsSchema',
    PreparedSettingsSchema.maxBytes,
    {'schemaVersion', 'definitions'},
  );
  if (document['schemaVersion'] is! int ||
      document['schemaVersion'] != PreparedSettingsSchema.schemaVersion) {
    throw const FormatException(
      'settingsSchema.schemaVersion must be integer 1.',
    );
  }
  final definitions = document['definitions'];
  if (definitions is! List<Object?> ||
      definitions.length > PreparedSettingsSchema.maxDefinitions) {
    throw const FormatException(
      'settingsSchema.definitions must be an array with at most '
      '${PreparedSettingsSchema.maxDefinitions} entries.',
    );
  }
  final owner = SettingOwnerId(pluginId.value);
  try {
    return PreparedSettingsSchema._(
      artifactUri: uri,
      definitions: [
        for (var index = 0; index < definitions.length; index++)
          _settingDefinition(
            definitions[index],
            'settingsSchema.definitions[$index]',
            owner,
          ),
      ],
    );
  } on ArgumentError catch (error) {
    throw FormatException('settingsSchema: ${error.message}');
  } on InvalidSettingValue catch (error) {
    throw FormatException('settingsSchema: $error');
  } on DuplicateSettingId catch (error) {
    throw FormatException('settingsSchema: $error');
  }
}

Future<Map<String, Object?>> _schemaDocument(
  Uri uri,
  String label,
  int maxBytes,
  Set<String> fields,
) async {
  // Limit the read itself, not only the decoded document or a prior file stat.
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in File.fromUri(uri).openRead(0, maxBytes + 1)) {
    bytes.add(chunk);
    if (bytes.length > maxBytes) {
      throw FormatException('$label must not exceed $maxBytes bytes.');
    }
  }
  return _object(jsonDecode(utf8.decode(bytes.takeBytes())), label, fields);
}

Future<PreparedRecordsSchema> _recordsSchema(
  Object? reference,
  Directory directory,
  PluginId owner,
) async {
  final uri = await _artifact(reference, 'recordsSchema', directory);
  final document = await _schemaDocument(
    uri,
    'recordsSchema',
    PreparedRecordsSchema.maxBytes,
    {'schemaVersion', 'recordTypes'},
  );
  if (document['schemaVersion'] is! int ||
      document['schemaVersion'] != PreparedRecordsSchema.schemaVersion) {
    throw const FormatException(
      'recordsSchema.schemaVersion must be integer 1.',
    );
  }
  final definitions = document['recordTypes'];
  if (definitions is! List<Object?> ||
      definitions.length > PreparedRecordsSchema.maxRecordTypes) {
    throw const FormatException(
      'recordsSchema.recordTypes must be an array with at most '
      '${PreparedRecordsSchema.maxRecordTypes} entries.',
    );
  }
  try {
    return PreparedRecordsSchema._(
      artifactUri: uri,
      definitions: [
        for (var index = 0; index < definitions.length; index++)
          _recordTypeDefinition(
            definitions[index],
            'recordsSchema.recordTypes[$index]',
            owner,
          ),
      ],
    );
  } on ArgumentError catch (error) {
    throw FormatException('recordsSchema: ${error.message}');
  } on DuplicateRecordTypeId catch (error) {
    throw FormatException('recordsSchema: $error');
  } on ConflictingRecordCollectionLabel catch (error) {
    throw FormatException('recordsSchema: $error');
  }
}

RecordTypeDefinition _recordTypeDefinition(
  Object? value,
  String label,
  PluginId owner,
) {
  final definition = _object(value, label, {
    'id',
    'collection',
    'collectionLabel',
    'label',
    'description',
    'fields',
    'displayField',
    'filenameField',
    'formBehavior',
    'credentialSlots',
  });
  final fields = definition['fields'];
  if (fields is! List<Object?> ||
      fields.length > PreparedRecordsSchema.maxFields) {
    throw FormatException(
      '$label.fields must be an array with at most '
      '${PreparedRecordsSchema.maxFields} entries.',
    );
  }
  final credentialSlots = definition.containsKey('credentialSlots')
      ? definition['credentialSlots']
      : const <Object?>[];
  if (credentialSlots is! List<Object?> ||
      credentialSlots.length > PreparedRecordsSchema.maxCredentialSlots) {
    throw FormatException(
      '$label.credentialSlots must be an array with at most '
      '${PreparedRecordsSchema.maxCredentialSlots} entries.',
    );
  }
  return RecordTypeDefinition(
    id: RecordTypeId(
      _schemaText(
        definition['id'],
        '$label.id',
        PreparedRecordsSchema.maxIdLength,
      ),
    ),
    owner: owner,
    collection: RecordCollectionId(
      _text(definition['collection'], '$label.collection'),
    ),
    collectionLabel: _schemaText(
      definition['collectionLabel'],
      '$label.collectionLabel',
      PreparedRecordsSchema.maxLabelLength,
    ),
    label: _schemaText(
      definition['label'],
      '$label.label',
      PreparedRecordsSchema.maxLabelLength,
    ),
    description: definition.containsKey('description')
        ? _schemaText(
            definition['description'],
            '$label.description',
            PreparedRecordsSchema.maxDescriptionLength,
          )
        : null,
    fields: [
      for (var index = 0; index < fields.length; index++)
        _recordFieldDefinition(fields[index], '$label.fields[$index]'),
    ],
    displayField: definition.containsKey('displayField')
        ? RecordFieldId(
            _text(definition['displayField'], '$label.displayField'),
          )
        : null,
    filenameField: definition.containsKey('filenameField')
        ? RecordFieldId(
            _text(definition['filenameField'], '$label.filenameField'),
          )
        : null,
    formBehavior: definition.containsKey('formBehavior')
        ? ExtensionId(
            _schemaText(
              definition['formBehavior'],
              '$label.formBehavior',
              PreparedRecordsSchema.maxIdLength,
            ),
          )
        : null,
    credentialSlots: [
      for (var index = 0; index < credentialSlots.length; index++)
        _recordCredentialSlotDefinition(
          credentialSlots[index],
          '$label.credentialSlots[$index]',
        ),
    ],
  );
}

RecordCredentialSlotDefinition _recordCredentialSlotDefinition(
  Object? value,
  String label,
) {
  final definition = _object(value, label, {
    'id',
    'label',
    'kind',
    'presentation',
  });
  final kind = _text(definition['kind'], '$label.kind');
  return RecordCredentialSlotDefinition(
    id: RecordCredentialSlotId(_text(definition['id'], '$label.id')),
    label: _schemaText(
      definition['label'],
      '$label.label',
      RecordCredentialSlotDefinition.maxLabelLength,
    ),
    kind: switch (kind) {
      'secret-text' => RecordCredentialKind.secretText,
      'managed' => RecordCredentialKind.managed,
      _ => throw FormatException('$label.kind is unsupported.'),
    },
    presentation: definition.containsKey('presentation')
        ? ExtensionId(
            _schemaText(
              definition['presentation'],
              '$label.presentation',
              RecordCredentialSlotDefinition.maxPresentationIdLength,
            ),
          )
        : null,
  );
}

RecordFieldDefinition<Object> _recordFieldDefinition(
  Object? value,
  String label,
) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  final kind = _text(value['type'], '$label.type');
  _object(value, label, {
    'id',
    'label',
    'description',
    'type',
    'required',
    'editor',
    if (kind == 'enum') 'unsetLabel',
    if (kind == 'struct') 'properties',
    ..._scalarConstraintKeys(kind),
  });
  final required = value['required'];
  if (required is! bool) {
    throw FormatException('$label.required must be a boolean.');
  }
  return RecordFieldDefinition(
    id: RecordFieldId(_text(value['id'], '$label.id')),
    label: _schemaText(
      value['label'],
      '$label.label',
      PreparedRecordsSchema.maxLabelLength,
    ),
    description: value.containsKey('description')
        ? _schemaText(
            value['description'],
            '$label.description',
            PreparedRecordsSchema.maxDescriptionLength,
          )
        : null,
    type: kind == 'struct'
        ? _structuredRecordType(value['properties'], '$label.properties')
        : _recordScalarType(value, label),
    required: required,
    unsetLabel: value.containsKey('unsetLabel')
        ? _schemaText(
            value['unsetLabel'],
            '$label.unsetLabel',
            PreparedRecordsSchema.maxLabelLength,
          )
        : null,
    editor: value.containsKey('editor')
        ? _recordFieldEditor(value['editor'], '$label.editor')
        : null,
  );
}

StructuredRecordFieldType _structuredRecordType(Object? value, String label) {
  const max = StructuredRecordFieldType.maxProperties;
  if (value is! List<Object?> || value.isEmpty || value.length > max) {
    throw FormatException('$label must be an array with 1..$max entries.');
  }
  final properties = <RecordFieldId, SettingType<Object>>{};
  for (var i = 0; i < value.length; i++) {
    final property = value[i];
    final path = '$label[$i]';
    if (property is! Map<String, Object?>) {
      throw FormatException('$path must be an object.');
    }
    final kind = _text(property['type'], '$path.type');
    _object(property, path, {'id', 'type', ..._scalarConstraintKeys(kind)});
    final id = RecordFieldId(_text(property['id'], '$path.id'));
    if (properties.containsKey(id)) {
      throw FormatException('$path duplicates property $id.');
    }
    properties[id] = _recordScalarType(property, path);
  }
  return StructuredRecordFieldType(properties);
}

SettingType<Object> _recordScalarType(
  Map<String, Object?> value,
  String label,
) => _scalarType(
  value,
  label,
  maxEnumOptions: PreparedRecordsSchema.maxEnumOptions,
  maxLabelLength: PreparedRecordsSchema.maxLabelLength,
);

RecordFieldEditor _recordFieldEditor(Object? value, String label) {
  if (value is Map<String, Object?>) {
    final editor = _object(value, label, {'extensionId'});
    return ContributedRecordFieldEditor(
      ExtensionId(
        _schemaText(
          editor['extensionId'],
          '$label.extensionId',
          PreparedRecordsSchema.maxIdLength,
        ),
      ),
    );
  }
  return switch (value) {
    'markdown' => RecordFieldEditor.markdown,
    _ => throw FormatException(
      '$label must be a built-in editor name or an object with an extensionId.',
    ),
  };
}

SettingDefinition<Object> _settingDefinition(
  Object? value,
  String label,
  SettingOwnerId owner,
) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  final definition = value;
  final kind = _text(definition['type'], '$label.type');
  final allowed = {
    'id',
    'type',
    'default',
    'label',
    'category',
    'section',
    'description',
    ..._scalarConstraintKeys(kind),
  };
  _object(definition, label, allowed);
  return SettingDefinition(
    id: SettingId(
      _schemaText(
        definition['id'],
        '$label.id',
        PreparedSettingsSchema.maxIdLength,
      ),
    ),
    owner: owner,
    label: _schemaText(
      definition['label'],
      '$label.label',
      PreparedSettingsSchema.maxLabelLength,
    ),
    category: _schemaText(
      definition['category'],
      '$label.category',
      PreparedSettingsSchema.maxLabelLength,
    ),
    section: _schemaText(
      definition['section'],
      '$label.section',
      PreparedSettingsSchema.maxLabelLength,
    ),
    description: definition.containsKey('description')
        ? _schemaText(
            definition['description'],
            '$label.description',
            PreparedSettingsSchema.maxDescriptionLength,
          )
        : null,
    type: _scalarType(
      definition,
      label,
      maxEnumOptions: PreparedSettingsSchema.maxEnumOptions,
      maxLabelLength: PreparedSettingsSchema.maxLabelLength,
    ),
    defaultValue: definition['default'],
  );
}

List<String> _scalarConstraintKeys(String kind) => switch (kind) {
  'integer' => const ['minimum', 'maximum'],
  'string' => const ['nonBlank', 'maxLength', 'rejectAsciiControls', 'format'],
  'enum' => const ['options'],
  _ => const [],
};

SettingType<Object> _scalarType(
  Map<String, Object?> definition,
  String label, {
  required int maxEnumOptions,
  required int maxLabelLength,
}) {
  final kind = _text(definition['type'], '$label.type');
  int? bound(String field) {
    if (!definition.containsKey(field)) return null;
    final value = definition[field];
    if (value is! int) {
      throw FormatException('$label.$field must be an integer.');
    }
    return value;
  }

  bool flag(String field) {
    if (!definition.containsKey(field)) return false;
    final value = definition[field];
    if (value is! bool) {
      throw FormatException('$label.$field must be a boolean.');
    }
    return value;
  }

  final SettingType<Object> type;
  switch (kind) {
    case 'boolean':
      type = const BooleanSettingType();
    case 'integer':
      type = IntegerSettingType(
        minimum: bound('minimum'),
        maximum: bound('maximum'),
      );
    case 'string':
      type = StringSettingType.constrained(
        nonBlank: flag('nonBlank'),
        maxLength: bound('maxLength'),
        rejectAsciiControls: flag('rejectAsciiControls'),
        format: !definition.containsKey('format')
            ? null
            : switch (definition['format']) {
                'adele-public-id' => StringSettingFormat.adelePublicId,
                _ => throw FormatException(
                  '$label.format must be adele-public-id.',
                ),
              },
      );
    case 'enum':
      final options = definition['options'];
      if (options is! List<Object?> || options.length > maxEnumOptions) {
        throw FormatException(
          '$label.options must be an array with at most '
          '$maxEnumOptions entries.',
        );
      }
      type = EnumSettingType([
        for (var index = 0; index < options.length; index++)
          _settingEnumOption(
            options[index],
            '$label.options[$index]',
            maxLabelLength,
          ),
      ]);
    default:
      throw FormatException('$label.type is unsupported.');
  }
  return type;
}

SettingEnumOption _settingEnumOption(
  Object? value,
  String label,
  int maxLabelLength,
) {
  final option = _object(value, label, {'value', 'label'});
  return SettingEnumOption(
    _schemaText(option['value'], '$label.value', maxLabelLength),
    label: option.containsKey('label')
        ? _schemaText(option['label'], '$label.label', maxLabelLength)
        : null,
  );
}

String _schemaText(Object? value, String label, int limit) {
  final text = _text(value, label, blank: true);
  if (text.length > limit) {
    throw FormatException('$label must not exceed $limit UTF-16 code units.');
  }
  return text;
}

Future<PreparedFrontendComponent> _frontend(
  Object? value,
  Directory directory,
  PluginId owner,
  PreparedRecordsSchema? recordsSchema,
  List<PreparedRecordApplyHandler> applyHandlers,
) async {
  final frontend = _object(value, 'components.frontend', {
    'artifact',
    'presentations',
    'extensions',
  });
  final presentations = frontend['presentations'];
  if (presentations is! List<Object?>) {
    throw const FormatException('frontend.presentations must be an array.');
  }
  final descriptors = <PreparedPresentationDescriptor>[
    for (var index = 0; index < presentations.length; index++)
      _presentation(presentations[index], 'frontend.presentations[$index]'),
  ];
  final extensions = frontend.containsKey('extensions')
      ? frontend['extensions']
      : const <Object?>[];
  if (extensions is! List<Object?>) {
    throw const FormatException('frontend.extensions must be an array.');
  }
  final extensionDescriptors = <PreparedFrontendExtension>[
    for (var index = 0; index < extensions.length; index++)
      _extension(extensions[index], 'frontend.extensions[$index]'),
  ];
  return PreparedFrontendComponent(
    artifactUri: await _artifact(
      frontend['artifact'],
      'frontend.artifact',
      directory,
    ),
    presentations: descriptors,
    extensions: extensionDescriptors,
  ).._validateSettingsExtensions(owner, recordsSchema, applyHandlers);
}

PreparedFrontendExtension _extension(Object? value, String label) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  String text(String field) => _text(value[field], '$label.$field');
  switch (text('kind')) {
    case 'settingsFormBehavior':
      _object(value, label, {'kind', 'extensionId', 'library', 'entrypoint'});
      return PreparedSettingsFormBehaviorExtension(
        extensionId: ExtensionId(
          _schemaText(
            value['extensionId'],
            '$label.extensionId',
            PreparedRecordsSchema.maxIdLength,
          ),
        ),
        library: text('library'),
        entrypoint: text('entrypoint'),
      );
    case 'command':
      _object(value, label, {
        'kind',
        'extensionId',
        'commandId',
        'label',
        'library',
        'entrypoint',
      });
      try {
        return PreparedCommandExtension(
          extensionId: ExtensionId(text('extensionId')),
          commandId: CommandId(text('commandId')),
          label: _text(value['label'], '$label.label', blank: true),
          library: _library(value['library'], '$label.library'),
          entrypoint: _entrypoint(value['entrypoint'], '$label.entrypoint'),
        );
      } on ArgumentError catch (error) {
        throw FormatException('$label.label: ${error.message}');
      }
    case 'sessionCommand':
      _object(value, label, {
        'kind',
        'extensionId',
        'commandId',
        'label',
        'library',
        'entrypoint',
        'backendServices',
        'clipboardWrite',
        'feedback',
      });
      for (final field in ['clipboardWrite', 'feedback']) {
        if (value.containsKey(field) && value[field] is! bool) {
          throw FormatException('$label.$field must be a boolean.');
        }
      }
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      try {
        return PreparedSessionCommandExtension(
          extensionId: ExtensionId(text('extensionId')),
          commandId: CommandId(text('commandId')),
          label: _text(value['label'], '$label.label', blank: true),
          library: _library(value['library'], '$label.library'),
          entrypoint: _entrypoint(value['entrypoint'], '$label.entrypoint'),
          backendServices: services.cast<String>(),
          clipboardWrite: value['clipboardWrite'] == true,
          feedback: value['feedback'] == true,
        );
      } on ArgumentError catch (error) {
        throw FormatException('$label.label: ${error.message}');
      }
    case 'consoleActionCommand':
      _object(value, label, {
        'kind',
        'extensionId',
        'commandId',
        'consoleExtensionId',
        'actionId',
      });
      return PreparedConsoleActionCommandExtension(
        extensionId: ExtensionId(text('extensionId')),
        commandId: CommandId(text('commandId')),
        consoleExtensionId: ExtensionId(text('consoleExtensionId')),
        actionId: _consoleActionId(value['actionId'], '$label.actionId'),
      );
    case 'mainContentVisibilityCommand':
      _object(value, label, {
        'kind',
        'extensionId',
        'commandId',
        'label',
        'mainContentExtensionId',
      });
      try {
        return PreparedMainContentVisibilityCommandExtension(
          extensionId: ExtensionId(text('extensionId')),
          commandId: CommandId(text('commandId')),
          label: text('label'),
          mainContentExtensionId: ExtensionId(text('mainContentExtensionId')),
        );
      } on ArgumentError catch (error) {
        throw FormatException('$label: ${error.message}');
      }
    case 'mainContentActionCommand':
      _object(value, label, {
        'kind',
        'extensionId',
        'commandId',
        'mainContentExtensionId',
        'actionId',
      });
      return PreparedMainContentActionCommandExtension(
        extensionId: ExtensionId(text('extensionId')),
        commandId: CommandId(text('commandId')),
        mainContentExtensionId: ExtensionId(text('mainContentExtensionId')),
        actionId: text('actionId'),
      );
    case 'projectSelector':
      _object(value, label, {
        'kind',
        'extensionId',
        'projectProviderId',
        'displayName',
        'library',
        'entrypoint',
      });
      final library = _library(value['library'], '$label.library');
      final entrypoint = _entrypoint(value['entrypoint'], '$label.entrypoint');
      final ProviderId projectProviderId;
      try {
        projectProviderId = ProviderId(text('projectProviderId'));
      } on InvalidCapabilityIdentity catch (error) {
        throw FormatException('$label.projectProviderId: ${error.message}');
      }
      return PreparedProjectSelectorExtension(
        extensionId: ExtensionId(text('extensionId')),
        projectProviderId: projectProviderId,
        displayName: text('displayName'),
        library: library,
        entrypoint: entrypoint,
      );
    default:
      throw FormatException('$label.kind is unsupported.');
  }
}

PreparedPresentationDescriptor _presentation(Object? value, String label) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  String text(String field) => _text(value[field], '$label.$field');
  switch (text('role')) {
    case 'settingsCredentialPresentation':
      _object(value, label, {
        'role',
        'extensionId',
        'library',
        'entrypoint',
        'service',
        'unary',
        'stream',
        'mutating',
      });
      List<String> methods(String field) {
        final items = value[field];
        if (items is! List<Object?> ||
            items.length > PreparedSettingsCredentialPresentation.maxMethods ||
            items.any((item) => item is! String)) {
          throw FormatException(
            '$label.$field must be a bounded array of method names.',
          );
        }
        return items.cast<String>();
      }
      return PreparedSettingsCredentialPresentation(
        extensionId: ExtensionId(
          _schemaText(
            value['extensionId'],
            '$label.extensionId',
            RecordCredentialSlotDefinition.maxPresentationIdLength,
          ),
        ),
        library: text('library'),
        entrypoint: text('entrypoint'),
        service: text('service'),
        unary: methods('unary'),
        stream: methods('stream'),
        mutating: value.containsKey('mutating')
            ? methods('mutating')
            : const [],
      );
    case 'settingsFieldEditor':
      _object(value, label, {
        'role',
        'extensionId',
        'library',
        'entrypoint',
        'associatedAccess',
      });
      final grants = value.containsKey('associatedAccess')
          ? value['associatedAccess']
          : const <Object?>[];
      if (grants is! List<Object?> ||
          grants.length >
              PreparedSettingsFieldEditorPresentation.maxAssociatedAccess) {
        throw FormatException(
          '$label.associatedAccess must be a bounded array.',
        );
      }
      return PreparedSettingsFieldEditorPresentation(
        extensionId: ExtensionId(text('extensionId')),
        library: text('library'),
        entrypoint: text('entrypoint'),
        associatedAccess: [
          for (final grant in grants)
            _associatedAccess(grant, '$label.associatedAccess'),
        ],
      );
    case 'sessionAccessory':
      _object(value, label, {
        'role',
        'extensionId',
        'location',
        'order',
        'library',
        'entrypoint',
        'backendServices',
        'observesRecordTypes',
      });
      final order = value['order'];
      if (order is! int) {
        throw FormatException('$label.order must be an integer.');
      }
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      return PreparedSessionAccessoryPresentation(
        extensionId: ExtensionId(text('extensionId')),
        location: text('location'),
        order: order,
        library: text('library'),
        entrypoint: text('entrypoint'),
        backendServices: services.cast<String>(),
        observesRecordTypes: _recordTypeEntries(
          value,
          'observesRecordTypes',
          label,
        ),
      );
    case 'mainContent':
      _object(value, label, {
        'role',
        'extensionId',
        'order',
        'library',
        'initialize',
        'rememberedVisibility',
        'entrypoint',
        'sessionExecution',
        'sessionFeedback',
        'backendServices',
        'optionalBackendServices',
        'capabilities',
        'environmentReadCapabilities',
        'environmentBufferedProcessCapabilities',
        'strategyAffinity',
        'actions',
        'operations',
        'closeOperation',
        'exitOperation',
        'displaySourceFileOperation',
        'retainedData',
        'nativeCodeEditor',
        'richDocumentEditor',
        'environmentTextFiles',
        'canRequestSourceDisplay',
        'canInspectSessionContent',
      });
      final order = value['order'];
      if (order is! int) {
        throw FormatException('$label.order must be an integer.');
      }
      final execution = value.containsKey('sessionExecution')
          ? value['sessionExecution']
          : false;
      if (execution is! bool) {
        throw FormatException('$label.sessionExecution must be a boolean.');
      }
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      final optionalServices = value.containsKey('optionalBackendServices')
          ? value['optionalBackendServices']
          : const <String>[];
      if (optionalServices is! List<Object?> ||
          optionalServices.any((item) => item is! String)) {
        throw FormatException(
          '$label.optionalBackendServices must be a string array.',
        );
      }
      List<CapabilityKey> capabilityKeys(String field) => _capabilityKeys(
        value.containsKey(field) ? value[field] : const <Object?>[],
        '$label.$field',
      );
      final affinity = value.containsKey('strategyAffinity')
          ? switch (value['strategyAffinity']) {
              'independent' => PreparedStrategyAffinity.independent,
              'owningBackend' => PreparedStrategyAffinity.owningBackend,
              _ => throw FormatException(
                '$label.strategyAffinity is unsupported.',
              ),
            }
          : PreparedStrategyAffinity.independent;
      final actions = value.containsKey('actions')
          ? value['actions']
          : const <Object?>[];
      if (actions is! List<Object?>) {
        throw FormatException('$label.actions must be an array.');
      }
      final actionDescriptors = <PreparedMainContentAction>[];
      for (var index = 0; index < actions.length; index++) {
        final actionLabel = '$label.actions[$index]';
        final action = _object(actions[index], actionLabel, {
          'id',
          'label',
          'entrypoint',
        });
        actionDescriptors.add(
          PreparedMainContentAction(
            id: _text(action['id'], '$actionLabel.id'),
            label: _text(action['label'], '$actionLabel.label'),
            entrypoint: _entrypoint(
              action['entrypoint'],
              '$actionLabel.entrypoint',
            ),
          ),
        );
      }
      final operations = value.containsKey('operations')
          ? value['operations']
          : const <String, Object?>{};
      if (operations is! Map<String, Object?>) {
        throw FormatException('$label.operations must be an object.');
      }
      bool permission(String field) {
        final permission = value.containsKey(field) ? value[field] : false;
        if (permission is! bool) {
          throw FormatException('$label.$field must be a boolean.');
        }
        return permission;
      }

      if (value.containsKey('initialize') ==
          value.containsKey('rememberedVisibility')) {
        throw FormatException(
          'Specify exactly one of $label.initialize or $label.rememberedVisibility.',
        );
      }
      PreparedRememberedVisibility? singleton;
      if (value.containsKey('rememberedVisibility')) {
        final field = '$label.rememberedVisibility';
        final data = _object(value['rememberedVisibility'], field, {
          'paneId',
          'title',
          'defaultVisible',
        });
        final visible = data['defaultVisible'];
        if (visible is! bool) {
          throw FormatException('$field.defaultVisible must be a boolean.');
        }
        singleton = PreparedRememberedVisibility(
          paneId: _text(data['paneId'], '$field.paneId'),
          title: _text(data['title'], '$field.title'),
          defaultVisible: visible,
        );
      }
      return PreparedMainContentPresentation(
        extensionId: ExtensionId(text('extensionId')),
        order: order,
        library: _library(value['library'], '$label.library'),
        initialize: singleton == null
            ? _entrypoint(value['initialize'], '$label.initialize')
            : null,
        rememberedVisibility: singleton,
        entrypoint: _entrypoint(value['entrypoint'], '$label.entrypoint'),
        sessionExecution: execution,
        sessionFeedback: permission('sessionFeedback'),
        backendServices: services.cast<String>(),
        optionalBackendServices: optionalServices.cast<String>(),
        capabilities: capabilityKeys('capabilities'),
        environmentReadCapabilities: capabilityKeys(
          'environmentReadCapabilities',
        ),
        environmentBufferedProcessCapabilities: capabilityKeys(
          'environmentBufferedProcessCapabilities',
        ),
        strategyAffinity: affinity,
        actions: actionDescriptors,
        operations: {
          for (final operation in operations.entries)
            _text(operation.key, '$label.operations key'): _entrypoint(
              operation.value,
              '$label.operations.${operation.key}',
            ),
        },
        closeOperation: value.containsKey('closeOperation')
            ? text('closeOperation')
            : null,
        exitOperation: value.containsKey('exitOperation')
            ? text('exitOperation')
            : null,
        displaySourceFileOperation:
            value.containsKey('displaySourceFileOperation')
            ? text('displaySourceFileOperation')
            : null,
        retainedData: permission('retainedData'),
        nativeCodeEditor: permission('nativeCodeEditor'),
        richDocumentEditor: permission('richDocumentEditor'),
        environmentTextFiles: permission('environmentTextFiles'),
        canRequestSourceDisplay: permission('canRequestSourceDisplay'),
        canInspectSessionContent: permission('canInspectSessionContent'),
      );
    case 'console':
      _object(value, label, {
        'role',
        'extensionId',
        'library',
        'entrypoint',
        'actions',
        'readOnly',
        'keepAlive',
        'backendServices',
      });
      final readOnly = value['readOnly'] ?? false;
      if (readOnly is! bool ||
          (value.containsKey('readOnly') && value['readOnly'] == null)) {
        throw FormatException('$label.readOnly must be a boolean.');
      }
      final keepAlive = value['keepAlive'] ?? false;
      if (keepAlive is! bool ||
          (value.containsKey('keepAlive') && value['keepAlive'] == null)) {
        throw FormatException('$label.keepAlive must be a boolean.');
      }
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      final actions = value['actions'];
      if (actions is! List<Object?>) {
        throw FormatException('$label.actions must be an array.');
      }
      final descriptors = <PreparedConsoleAction>[];
      for (var index = 0; index < actions.length; index++) {
        final actionLabel = '$label.actions[$index]';
        final action = _object(actions[index], actionLabel, {
          'id',
          'label',
          'entrypoint',
        });
        descriptors.add(
          PreparedConsoleAction(
            id: _text(action['id'], '$actionLabel.id'),
            label: _text(action['label'], '$actionLabel.label'),
            entrypoint: _entrypoint(
              action['entrypoint'],
              '$actionLabel.entrypoint',
            ),
          ),
        );
      }
      return PreparedConsolePresentation(
        extensionId: ExtensionId(text('extensionId')),
        library: _library(value['library'], '$label.library'),
        entrypoint: _entrypoint(value['entrypoint'], '$label.entrypoint'),
        actions: descriptors,
        readOnly: readOnly,
        keepAlive: keepAlive,
        backendServices: services.cast<String>(),
      );
    case 'taskBrowser':
      _object(value, label, {
        'role',
        'library',
        'extensionId',
        'displayName',
        'entrypoint',
      });
      return PreparedTaskBrowserPresentation(
        extensionId: ExtensionId(text('extensionId')),
        displayName: text('displayName'),
        library: text('library'),
        entrypoint: text('entrypoint'),
      );
    case 'sessionContentInspection':
      _object(value, label, {
        'role',
        'extensionId',
        'contentKind',
        'library',
        'entrypoint',
        'backendServices',
      });
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      return PreparedSessionContentInspection(
        extensionId: ExtensionId(text('extensionId')),
        contentKind: _text(
          value['contentKind'],
          '$label.contentKind',
          blank: true,
        ),
        library: _library(value['library'], '$label.library'),
        entrypoint: _entrypoint(value['entrypoint'], '$label.entrypoint'),
        backendServices: services.cast<String>(),
      );
    case 'toolActivity':
      _object(value, label, {
        'role',
        'library',
        'toolId',
        'inspectionExtensionId',
        'compactExtensionId',
        'inspectionEntrypoint',
        'compactEntrypoint',
        'backendServices',
        'consoleExtensions',
      });
      final services = value.containsKey('backendServices')
          ? value['backendServices']
          : const <String>[];
      if (services is! List<Object?> ||
          services.any((item) => item is! String)) {
        throw FormatException('$label.backendServices must be a string array.');
      }
      final consoles = value.containsKey('consoleExtensions')
          ? value['consoleExtensions']
          : const <String>[];
      if (consoles is! List<Object?> ||
          consoles.any((item) => item is! String)) {
        throw FormatException(
          '$label.consoleExtensions must be a string array.',
        );
      }
      return PreparedToolActivityPresentation(
        toolId: ToolId(text('toolId')),
        inspectionExtensionId: ExtensionId(text('inspectionExtensionId')),
        compactExtensionId: ExtensionId(text('compactExtensionId')),
        inspectionEntrypoint: text('inspectionEntrypoint'),
        compactEntrypoint: text('compactEntrypoint'),
        library: text('library'),
        backendServices: services.cast<String>(),
        consoleExtensions: consoles.cast<String>().map(ExtensionId.new),
      );
    case 'modelNativeActivity':
      _object(value, label, {
        'role',
        'library',
        'presentationKind',
        'inspectionExtensionId',
        'compactExtensionId',
        'inspectionEntrypoint',
        'compactEntrypoint',
      });
      return PreparedModelNativeActivityPresentation(
        presentationKind: text('presentationKind'),
        inspectionExtensionId: ExtensionId(text('inspectionExtensionId')),
        compactExtensionId: ExtensionId(text('compactExtensionId')),
        inspectionEntrypoint: text('inspectionEntrypoint'),
        compactEntrypoint: text('compactEntrypoint'),
        library: text('library'),
      );
    default:
      throw FormatException('$label.role is unsupported.');
  }
}

List<CapabilityKey> _backendConsumedCapabilityKeys(
  Iterable<CapabilityKey> capabilities,
) {
  final keys = <CapabilityKey>[];
  final seen = <CapabilityKey>{};
  for (final key in capabilities) {
    if (keys.length ==
        PreparedPluginInstallation.maxBackendConsumedCapabilities) {
      throw const FormatException(
        'backend.consumesCapabilities must not exceed '
        '${PreparedPluginInstallation.maxBackendConsumedCapabilities} entries.',
      );
    }
    if (!seen.add(key)) {
      throw const FormatException(
        'backend.consumesCapabilities must not contain duplicates.',
      );
    }
    keys.add(key);
  }
  return List.unmodifiable(keys);
}

List<RecordTypeId> _backendConsumedRecordTypeIds(
  Iterable<RecordTypeId> recordTypes, {
  required PluginId owner,
  required PreparedRecordsSchema? schema,
}) {
  const field = 'backend.consumesRecordTypes';
  final ids = _recordTypeIds(
    recordTypes,
    field,
    PreparedPluginInstallation.maxBackendConsumedRecordTypes,
  );
  _validateOwnedRecordTypes(ids, field, owner, schema);
  return ids;
}

Iterable<RecordTypeId> _recordTypeEntries(
  Map<String, Object?> object,
  String field,
  String label,
) {
  if (!object.containsKey(field)) return const [];
  final entries = object[field];
  if (entries is! List<Object?>) {
    throw FormatException('$label.$field must be an array.');
  }
  return entries.map(
    (value) => RecordTypeId(
      _schemaText(
        value,
        '$label.$field entry',
        PreparedRecordsSchema.maxIdLength,
      ),
    ),
  );
}

List<RecordTypeId> _recordTypeIds(
  Iterable<RecordTypeId> recordTypes,
  String field,
  int limit,
) {
  final ids = <RecordTypeId>{};
  for (final id in recordTypes) {
    if (ids.length == limit) {
      throw FormatException('$field must not exceed $limit entries.');
    }
    _schemaText(id.value, '$field entry', PreparedRecordsSchema.maxIdLength);
    if (!ids.add(id)) {
      throw FormatException('$field must not contain duplicates.');
    }
  }
  return List.unmodifiable(ids);
}

void _validateOwnedRecordTypes(
  List<RecordTypeId> ids,
  String field,
  PluginId owner,
  PreparedRecordsSchema? schema,
) {
  if (ids.isEmpty) return;
  final owned = {
    for (final definition
        in schema?.definitions ?? const <RecordTypeDefinition>[])
      if (definition.owner == owner) definition.id,
  };
  if (!owned.containsAll(ids)) {
    throw FormatException(
      '$field must name exact owned recordsSchema definitions.',
    );
  }
}

List<PreparedRecordApplyHandler> _recordApplyHandlers(Object? value) {
  if (value is! List<Object?> ||
      value.length > PreparedRecordApplyHandler.maxHandlers) {
    throw const FormatException(
      'backend.appliesRecordTypes must be a bounded array.',
    );
  }
  return PreparedRecordApplyHandler.snapshot(
    value.map((entry) {
      const label = 'backend.appliesRecordTypes entry';
      final fields = _object(entry, label, {
        'recordType',
        'serviceId',
        'method',
      });
      try {
        return PreparedRecordApplyHandler(
          recordType: RecordTypeId(
            _schemaText(
              fields['recordType'],
              '$label.recordType',
              PreparedRecordsSchema.maxIdLength,
            ),
          ),
          serviceId: _schemaText(
            fields['serviceId'],
            '$label.serviceId',
            PreparedRecordApplyHandler.maxServiceIdLength,
          ),
          method: _schemaText(
            fields['method'],
            '$label.method',
            PreparedRecordApplyHandler.maxMethodLength,
          ),
        );
      } on FormatException {
        // Public identity constructors can include the input in their error.
        throw const FormatException(
          'Invalid backend.appliesRecordTypes identity.',
        );
      }
    }),
  );
}

void _validateApplyConsumption(
  List<PreparedRecordApplyHandler> handlers,
  List<RecordTypeId> validatedConsumedTypes,
) {
  // Consumption has already been matched to exact definitions of this installation.
  final consumed = validatedConsumedTypes.toSet();
  if (handlers.any((handler) => !consumed.contains(handler.recordType))) {
    throw const FormatException(
      'backend.appliesRecordTypes requires exact owned types in consumesRecordTypes.',
    );
  }
}

String _credentialSlotField(RecordCredentialKind kind) => switch (kind) {
  RecordCredentialKind.secretText => 'consumesCredentialSlots',
  RecordCredentialKind.managed => 'managesCredentialSlots',
};

List<PreparedBackendCredentialSlots> _backendCredentialSlots(
  Object? value,
  String label,
) {
  if (value is! List<Object?> ||
      value.length > PreparedPluginInstallation.maxBackendCredentialSlotTypes) {
    throw FormatException(
      '$label must be an array with at most '
      '${PreparedPluginInstallation.maxBackendCredentialSlotTypes} entries.',
    );
  }
  return [
    for (var index = 0; index < value.length; index++)
      _backendCredentialSlotDeclaration(value[index], '$label[$index]'),
  ];
}

PreparedBackendCredentialSlots _backendCredentialSlotDeclaration(
  Object? value,
  String label,
) {
  final declaration = _object(value, label, {'recordType', 'slots'});
  final slots = declaration['slots'];
  if (slots is! List<Object?> ||
      slots.length > PreparedRecordsSchema.maxCredentialSlots) {
    throw FormatException(
      '$label.slots must be an array with at most '
      '${PreparedRecordsSchema.maxCredentialSlots} entries.',
    );
  }
  final RecordTypeId recordType;
  try {
    recordType = RecordTypeId(
      _schemaText(
        declaration['recordType'],
        '$label.recordType',
        PreparedRecordsSchema.maxIdLength,
      ),
    );
  } on FormatException {
    throw FormatException(
      '$label.recordType must be a bounded record type ID.',
    );
  }
  final slotIds = <RecordCredentialSlotId>[];
  for (final slot in slots) {
    try {
      slotIds.add(RecordCredentialSlotId(_text(slot, '$label.slots entry')));
    } on FormatException {
      throw FormatException(
        '$label.slots entries must be bounded local slot IDs.',
      );
    }
  }
  return PreparedBackendCredentialSlots._(
    recordType: recordType,
    slots: slotIds,
    label: label,
  );
}

void _validateBackendCredentialSlots(
  List<PreparedBackendCredentialSlots> declarations, {
  required RecordCredentialKind kind,
  required PluginId owner,
  required PreparedRecordsSchema? schema,
  required List<RecordTypeId> consumedRecordTypes,
}) {
  if (declarations.isEmpty) return;
  final label = 'backend.${_credentialSlotField(kind)}';
  if (declarations.length >
      PreparedPluginInstallation.maxBackendCredentialSlotTypes) {
    throw FormatException(
      '$label must not exceed '
      '${PreparedPluginInstallation.maxBackendCredentialSlotTypes} entries.',
    );
  }
  final consumed = consumedRecordTypes.toSet();
  final owned = {
    for (final definition in schema?.definitions ?? <RecordTypeDefinition>[])
      if (definition.owner == owner) definition.id: definition,
  };
  final seen = <RecordTypeId>{};
  for (final declaration in declarations) {
    if (!seen.add(declaration.recordType)) {
      throw FormatException('$label must not repeat record types.');
    }
    final definition = owned[declaration.recordType];
    if (definition == null || !consumed.contains(declaration.recordType)) {
      throw FormatException(
        '$label must name exact owned recordsSchema '
        'definitions already in consumesRecordTypes.',
      );
    }
    final allowedSlots = {
      for (final slot in definition.credentialSlots)
        if (slot.kind == kind) slot.id,
    };
    if (!allowedSlots.containsAll(declaration.slots)) {
      throw FormatException(
        '$label must name declared ${kind == RecordCredentialKind.managed ? 'managed' : 'secret-text'} slots of that record type.',
      );
    }
  }
}

PreparedAssociatedCapabilityAccess _associatedAccess(
  Object? value,
  String label,
) {
  final pair = _object(value, label, {'observe', 'invokeAssociated'});
  (CapabilityKey, String) identity(String field) {
    final endpoint = _object(pair[field], '$label.$field', {
      'id',
      'majorVersion',
      'serviceId',
    });
    return (
      _capabilityKey(endpoint, '$label.$field'),
      _text(endpoint['serviceId'], '$label.$field.serviceId'),
    );
  }

  final (observe, service) = identity('observe');
  final (invoke, associatedService) = identity('invokeAssociated');
  return PreparedAssociatedCapabilityAccess(
    capability: observe,
    serviceId: service,
    associatedCapability: invoke,
    associatedServiceId: associatedService,
  );
}

CapabilityKey _capabilityKey(Map<String, Object?> fields, String label) {
  final version = fields['majorVersion'];
  if (version is! int) {
    throw FormatException('$label.majorVersion must be an integer.');
  }
  try {
    return CapabilityKey(
      id: CapabilityId(_text(fields['id'], '$label.id')),
      majorVersion: version,
    );
  } on CapabilityException catch (error) {
    throw FormatException('$label: ${error.message}');
  }
}

List<CapabilityKey> _capabilityKeys(
  Object? value,
  String label, {
  int? maxEntries,
}) {
  if (value is! List<Object?>) {
    throw FormatException('$label must be an array.');
  }
  if (maxEntries != null && value.length > maxEntries) {
    throw FormatException('$label must not exceed $maxEntries entries.');
  }
  final keys = <CapabilityKey>[];
  for (var index = 0; index < value.length; index++) {
    final capabilityLabel = '$label[$index]';
    final capability = _object(value[index], capabilityLabel, {
      'id',
      'majorVersion',
    });
    keys.add(_capabilityKey(capability, capabilityLabel));
  }
  return keys;
}

Future<Uri> _artifact(Object? value, String label, Directory directory) async {
  final artifact = _text(value, label);
  // Use a portable relative file path, not URI syntax or platform-dependent
  // separators. Reject dot segments before any normalization.
  if (RegExp(r'[:\\%?#<>"|*\x00-\x1f]').hasMatch(artifact) ||
      artifact
          .split('/')
          .any((part) => part.isEmpty || part == '.' || part == '..')) {
    throw FormatException(
      '$label must be a relative file path without traversal.',
    );
  }
  return _confinedFile(
    File.fromUri(directory.uri.resolveUri(Uri(path: artifact))),
    directory,
  );
}

Map<String, Object?> _object(Object? value, String label, Set<String> fields) {
  if (value is! Map<String, Object?>) {
    throw FormatException('$label must be an object.');
  }
  if (value.keys.any((key) => !fields.contains(key))) {
    throw FormatException('$label contains unsupported fields.');
  }
  return value;
}

String _text(Object? value, String label, {bool blank = false}) {
  if (value is! String || (!blank && value.trim().isEmpty)) {
    throw FormatException(
      '$label must be ${blank ? 'a' : 'a nonblank'} string.',
    );
  }
  return value;
}

String _library(Object? value, String label) {
  final library = _text(value, label);
  if (!RegExp(
        r'^package:[a-z_][a-z0-9_]*/(?:[A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.dart$',
      ).hasMatch(library) ||
      library.split('/').any((part) => part == '.' || part == '..')) {
    throw FormatException(
      '$label must be a canonical package: URI to a Dart library '
      'without traversal.',
    );
  }
  return library;
}

String _consoleActionId(Object? value, String label) =>
    _boundedAsciiId(value, label);

String _boundedAsciiId(Object? value, String label) {
  final id = _text(value, label);
  if (id.length > 128 ||
      !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._-]*$').hasMatch(id)) {
    throw FormatException('$label must be a bounded ASCII identifier.');
  }
  return id;
}

String _entrypoint(Object? value, String label) {
  final entrypoint = _text(value, label);
  if (!RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(entrypoint)) {
    throw FormatException('$label must be a single top-level Dart identifier.');
  }
  return entrypoint;
}

Future<Uri> _confinedFile(File file, Directory directory) async {
  final resolved = File(await file.resolveSymbolicLinks());
  if (!resolved.uri.toString().startsWith(directory.uri.toString())) {
    throw const FormatException('File resolves outside the installation.');
  }
  if (await FileSystemEntity.type(resolved.path) != FileSystemEntityType.file) {
    throw const FormatException('Installation file must be a regular file.');
  }
  return resolved.uri;
}
