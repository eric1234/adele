import 'dart:async';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:dart_eval/dart_eval_bridge.dart' show Runtime;
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../core/application_plugin_bootstrap.dart';
import '../core/global_settings_service.dart';
import '../core/prepared_settings.dart';
import '../core/resource_cleanup.dart';
import 'capability_access_bridge.dart';
import 'console_bridge.dart';
import 'directory_picker_bridge.dart';
import 'model_native_activity_bridge.dart';
import 'owning_backend_bridge.dart';
import 'prepared_console_host.dart';
import 'prepared_frontend.dart';
import 'prepared_main_content_host.dart';
import 'prepared_session_command.dart';
import 'prepared_session_services.dart';
import 'prepared_settings_form_behavior.dart';
import 'prepared_task_browser_host.dart';
import 'presentation_dialog_bridge.dart';
import 'session_accessory_bridge.dart';
import 'session_content_inspection_bridge.dart';
import 'settings_field_editor_bridge.dart';
import 'terminal_projection_bridge.dart';
import 'tool_activity_inspection_bridge.dart';

part 'prepared_settings_credential_presentation.dart';

enum ApplicationFrontendState { unconfigured, starting, ready, closing, closed }

enum InstalledFrontendState {
  pending,
  starting,
  active,
  failed,
  closing,
  closed,
}

/// Owns one startup snapshot of prepared frontends, independently of backends.
final class ApplicationFrontendBootstrap {
  ApplicationFrontendBootstrap({
    required ExtensionRegistry extensions,
    ApplicationPluginBootstrap? backends,
    GlobalSettingsService? Function()? presentationSettings,
    WindowSessionContext? sessionContext,
    void Function(String)? showCommandFeedback,
    PreparedSessionServices? sessionServices,
    PreparedTaskBrowserHost? taskBrowserHost,
    PreparedConsoleHost? consoleHost,
    PreparedMainContentHost? mainContentHost,
    this.loadSettings = PreparedSettingsSnapshot.load,
  }) : _extensions = extensions,
       _backends = backends,
       _presentationSettings = presentationSettings,
       _sessionContext = sessionContext,
       _showCommandFeedback = showCommandFeedback,
       _sessionServices = sessionServices,
       _taskBrowserHost = taskBrowserHost,
       _consoleHost = consoleHost,
       _mainContentHost = mainContentHost ?? PreparedMainContentHost();

  final ExtensionRegistry _extensions;
  final ApplicationPluginBootstrap? _backends;
  final GlobalSettingsService? Function()? _presentationSettings;
  final WindowSessionContext? _sessionContext;
  final void Function(String)? _showCommandFeedback;
  final PreparedSessionServices? _sessionServices;
  final PreparedTaskBrowserHost? _taskBrowserHost;
  final PreparedConsoleHost? _consoleHost;
  final PreparedMainContentHost _mainContentHost;
  final Future<PreparedSettingsSnapshot> Function(PreparedPluginCatalog)
  loadSettings;
  final List<InstalledFrontendActivation> _generations = [];
  final StreamController<ApplicationFrontendState> _changes =
      StreamController<ApplicationFrontendState>.broadcast();
  ApplicationFrontendState _state = ApplicationFrontendState.unconfigured;
  PreparedPluginCatalog? _catalog;
  Future<void>? _starting;
  Future<void>? _closing;

  ApplicationFrontendState get state => _state;
  PreparedPluginCatalog? get catalog => _catalog;
  List<InstalledFrontendActivation> get generations =>
      List.unmodifiable(_generations);
  Stream<ApplicationFrontendState> get changes => _changes.stream;

  Future<void> prepareToDeactivate(Session session) =>
      _mainContentHost.prepareToDeactivate(session);

  void unbind(Session session) => _mainContentHost.unbind(session);

  Future<bool> prepareToExit({
    Future<bool> Function()? confirmActiveWork,
    Duration waitingThreshold = const Duration(seconds: 5),
    Future<bool> Function(ExitPreflightIssue issue)? confirmIncomplete,
  }) => _mainContentHost.prepareToExit(
    confirmActiveWork: confirmActiveWork,
    waitingThreshold: waitingThreshold,
    confirmIncomplete: confirmIncomplete,
  );

  Future<void> stopMainContentOperations() => _mainContentHost.stopOperations();

  /// Both the field declaration and the live registration must belong to the
  /// same installation. Matching IDs, a copied schema, or a replacement
  /// registration cannot grant another frontend access to this draft.
  ExtensionBinding<SettingsFieldEditorContribution>? resolveSettingsFieldEditor(
    RecordTypeDefinition type,
    RecordFieldDefinition<Object> field,
  ) {
    final editor = field.editor;
    if (editor is! ContributedRecordFieldEditor ||
        !type.fields.any((entry) => identical(entry, field))) {
      return null;
    }
    return _resolveRecordExtension(
      type,
      settingsFieldEditorContributions,
      editor.extensionId,
    );
  }

  ExtensionBinding<SettingsFormBehaviorContribution>?
  resolveSettingsFormBehavior(RecordTypeDefinition type) =>
      _resolveRecordExtension(
        type,
        settingsFormBehaviorContributions,
        type.formBehavior,
      );

  ExtensionBinding<SettingsCredentialPresentationContribution>?
  resolveSettingsCredentialPresentation(
    RecordTypeDefinition type,
    RecordCredentialSlotDefinition slot,
  ) {
    if (slot.kind != RecordCredentialKind.managed ||
        !type.credentialSlots.any((entry) => identical(entry, slot))) {
      return null;
    }
    return _resolveRecordExtension(
      type,
      settingsCredentialPresentationContributions,
      slot.presentation,
    );
  }

  /// Only the application's saved Settings owner can mint this context. Keep
  /// its handle here: neither the public contribution nor eval needs the view.
  Widget? createSettingsCredentialPresentation({
    required GlobalSettingsService service,
    required RecordView record,
    required RecordTypeDefinition type,
    required RecordCredentialSlotDefinition slot,
    required bool Function() isActive,
    required Listenable retirement,
    VoidCallback? onMutationAdmitted,
  }) {
    if (!isActive() || !identical(service, _presentationSettings?.call())) {
      return null;
    }
    final binding = resolveSettingsCredentialPresentation(type, slot);
    if (binding == null) return null;
    final saved = service.savedRecordAuthority(record, type, slot);
    if (saved == null || !saved.value) return null;
    final context = _SavedCredentialContext(
      record.id.value,
      binding,
      () =>
          isActive() &&
          _state != ApplicationFrontendState.closing &&
          _state != ApplicationFrontendState.closed &&
          identical(service, _presentationSettings?.call()),
      retirement,
      saved,
      onMutationAdmitted,
    );
    try {
      return binding.value.createPresentation(context);
    } on Object {
      // Missing or retired backend: record details and ordinary edits survive.
      return null;
    }
  }

  ExtensionBinding<T>? _resolveRecordExtension<T extends Object>(
    RecordTypeDefinition type,
    ExtensionPoint<T> point,
    ExtensionId? extensionId,
  ) {
    if (extensionId == null ||
        _state == ApplicationFrontendState.closing ||
        _state == ApplicationFrontendState.closed) {
      return null;
    }
    for (final generation in _generations) {
      final definitions = generation.installation.recordsSchema?.definitions;
      if (generation.state != InstalledFrontendState.active ||
          definitions == null ||
          !definitions.any((entry) => identical(entry, type))) {
        continue;
      }
      for (final (pointId, id, registration) in generation._registrations) {
        if (pointId == point.value &&
            id == extensionId &&
            !registration.isClosed) {
          return _extensions
              .discover(point)
              .where(registration.owns)
              .singleOrNull;
        }
      }
    }
    return null;
  }

  /// Prepared selectors require their exact installation's provider registration,
  /// not merely a matching PluginId declared by an unrelated endpoint.
  void validateProjectProvider(
    ExtensionBinding<ProjectSelectorContribution> selector,
    ProviderBinding provider,
    ApplicationPluginBootstrap backends,
  ) {
    selector.validate();
    provider.endpointAs<CapabilityEndpoint>();
    if (selector.value.projectProviderId != provider.provider.id) {
      throw StateError('The selector names another Project provider.');
    }
    for (final generation in _generations) {
      if (generation.registrations.any((entry) => entry.owns(selector))) {
        final owner = backends.backendForInstallation(generation.installation);
        if (owner == null) {
          throw StateError(
            'The Project selector owning backend is unavailable.',
          );
        }
        owner.validateProviderOwnership(provider);
        return;
      }
    }
  }

  /// The caller shares the same discovered catalog with any other component
  /// owners. Startup never rescans, compiles, or consults backend availability.
  Future<void> start(PreparedPluginCatalog catalog) {
    if (_state != ApplicationFrontendState.unconfigured) {
      throw StateError('Application frontends have already started or closed.');
    }
    _catalog = catalog;
    _generations.addAll([
      for (final installation in catalog.installations)
        if (installation.frontend != null)
          InstalledFrontendActivation._(
            installation,
            _extensions,
            _backends,
            _presentationSettings,
            _sessionContext,
            _showCommandFeedback,
            _sessionServices,
            _taskBrowserHost,
            _consoleHost,
            _mainContentHost,
          ),
    ]);
    _setState(ApplicationFrontendState.starting);
    return _starting = _start();
  }

  Future<void> _start() async {
    final settings = await loadSettings(_catalog!);
    for (final generation in _generations) {
      if (_state == ApplicationFrontendState.closing) return;
      await generation._start(settings);
      _changes.add(_state);
    }
    if (_state != ApplicationFrontendState.closing) {
      _setState(ApplicationFrontendState.ready);
    }
  }

  /// Stops pending activation and Session Command operations while keeping
  /// mounted views alive during exit settlement. Final [close] owns all cleanup.
  void stopStarting() {
    if (_state == ApplicationFrontendState.closing ||
        _state == ApplicationFrontendState.closed) {
      return;
    }
    _setState(ApplicationFrontendState.closing);
    for (final generation in _generations) {
      generation._stopSessionCommands();
      if (generation.state == InstalledFrontendState.pending ||
          generation.state == InstalledFrontendState.starting) {
        // close retains this completion/failure for final owner cleanup.
        generation.close().ignore();
      }
    }
  }

  /// Flutter awaits exit observers sequentially. Retain their mounted widgets
  /// while revoking plugin authority; detach/dispose releases the retained UI.
  void retainPresentations() {
    stopStarting();
    for (final generation in _generations) {
      generation._generation?.retainPresentations();
    }
  }

  void releasePresentations() {
    for (final generation in _generations) {
      generation._generation?.releasePresentations();
    }
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    stopStarting();
    // Revoke all factories now, including a generation still reading its bytes.
    return _closing = _close([
      ?_starting,
      for (final generation in _generations) generation.close(),
    ]);
  }

  Future<void> _close(List<Future<void>> retiring) async {
    try {
      await closeResources([
        () async => await Future.wait(retiring),
        if (_taskBrowserHost case final host?) host.close,
        if (_consoleHost case final host?) host.close,
        _mainContentHost.close,
      ]);
    } finally {
      _setState(ApplicationFrontendState.closed);
      await _changes.close();
    }
  }

  void _setState(ApplicationFrontendState state) {
    _state = state;
    _changes.add(state);
  }
}

/// Exact registrations and bytes for one installed frontend generation.
/// A view's decode/entrypoint failure remains local to PreparedFrontend.
final class InstalledFrontendActivation {
  InstalledFrontendActivation._(
    this.installation,
    this._extensions,
    this._backends,
    this._presentationSettings,
    this._sessionContext,
    this._showCommandFeedback,
    this._sessionServices,
    this._taskBrowserHost,
    this._consoleHost,
    this._mainContentHost,
  );

  final PreparedPluginInstallation installation;
  final GlobalSettingsService? Function()? _presentationSettings;
  final ExtensionRegistry _extensions;
  final ApplicationPluginBootstrap? _backends;
  final WindowSessionContext? _sessionContext;
  final void Function(String)? _showCommandFeedback;
  final PreparedSessionServices? _sessionServices;
  final PreparedTaskBrowserHost? _taskBrowserHost;
  final PreparedConsoleHost? _consoleHost;
  final PreparedMainContentHost _mainContentHost;
  final List<(String, ExtensionId, ExtensionRegistration)> _registrations = [];
  final List<(ExtensionBinding<Object>, ExtensionRegistration)>
  _dependentCommands = [];
  final List<PreparedSessionCommand> _sessionCommands = [];
  InstalledFrontendState _state = InstalledFrontendState.pending;
  Object? _failure;
  PreparedFrontend? _generation;
  bool _closed = false;
  Future<void>? _starting;
  Future<void>? _closing;
  Future<void>? _releasing;

  InstalledFrontendState get state => _state;
  Object? get failure => _failure;
  List<ExtensionRegistration> get registrations => List.unmodifiable([
    for (final (_, _, registration) in _registrations) registration,
  ]);

  Future<void> _start(PreparedSettingsSnapshot settings) =>
      _closed ? Future<void>.value() : _starting = _activate(settings);

  Future<void> _activate(PreparedSettingsSnapshot settings) async {
    _state = InstalledFrontendState.starting;
    try {
      settings.validateInstallation(installation);
      final component = installation.frontend!;
      final generation = _generation = await PreparedFrontend.load(
        File.fromUri(component.artifactUri),
      );
      if (_closed) return;
      if (generation.failure case final failure?) throw failure;
      for (final accessory
          in component.presentations
              .whereType<PreparedSessionAccessoryPresentation>()) {
        generation.validateOperation(
          library: accessory.library,
          entrypoint: accessory.entrypoint,
        );
      }
      final consoleTargets =
          <
            PreparedConsoleActionCommandExtension,
            PreparedConsolePresentation
          >{};
      final visibilityTargets =
          <
            PreparedMainContentVisibilityCommandExtension,
            PreparedMainContentPresentation
          >{};
      final mainContentTargets =
          <
            PreparedMainContentActionCommandExtension,
            PreparedMainContentPresentation
          >{};
      for (final descriptor in component.extensions) {
        switch (descriptor) {
          case PreparedProjectSelectorExtension(
                :final library,
                :final entrypoint,
              ) ||
              PreparedSettingsFormBehaviorExtension(
                :final library,
                :final entrypoint,
              ) ||
              PreparedCommandExtension(:final library, :final entrypoint) ||
              PreparedSessionCommandExtension(
                :final library,
                :final entrypoint,
              ):
            generation.validateOperation(
              library: library,
              entrypoint: entrypoint,
            );
          case PreparedConsoleActionCommandExtension():
            final targets = component.presentations
                .whereType<PreparedConsolePresentation>()
                .where(
                  (target) =>
                      target.extensionId == descriptor.consoleExtensionId,
                )
                .toList();
            if (targets.length != 1 ||
                targets.single.readOnly ||
                targets.single.actions
                        .where((action) => action.id == descriptor.actionId)
                        .length !=
                    1) {
              throw StateError(
                'A Console action Command requires one exact sibling action.',
              );
            }
            consoleTargets[descriptor] = targets.single;
          case PreparedMainContentActionCommandExtension():
            final targets = component.presentations
                .whereType<PreparedMainContentPresentation>()
                .where(
                  (target) =>
                      target.extensionId == descriptor.mainContentExtensionId,
                )
                .toList();
            if (targets.length != 1 ||
                targets.single.actions
                        .where((action) => action.id == descriptor.actionId)
                        .length !=
                    1) {
              throw StateError(
                'A Main Content action Command requires one exact sibling action.',
              );
            }
            mainContentTargets[descriptor] = targets.single;
          case PreparedMainContentVisibilityCommandExtension():
            final target = component.presentations
                .whereType<PreparedMainContentPresentation>()
                .where(
                  (target) =>
                      target.extensionId == descriptor.mainContentExtensionId,
                )
                .singleOrNull;
            if (target == null || target.rememberedVisibility == null) {
              throw StateError(
                'A visibility Command requires one exact sibling remembered singleton.',
              );
            }
            visibilityTargets[descriptor] = target;
        }
      }
      final consoles =
          <
            PreparedConsolePresentation,
            ExtensionBinding<ConsoleContribution>
          >{};
      final mainContents =
          <
            PreparedMainContentPresentation,
            ExtensionBinding<MainContentContribution>
          >{};
      for (final descriptor in component.presentations) {
        if (_closed) return;
        switch (descriptor) {
          case PreparedSettingsCredentialPresentation():
            _registerCredentialPresentation(generation, descriptor);
          case PreparedSettingsFieldEditorPresentation():
            _registerSettingsFieldEditor(generation, descriptor);
          case PreparedSessionAccessoryPresentation():
            _registerSessionAccessory(generation, descriptor);
          case PreparedMainContentPresentation():
            for (final entrypoint in [
              ?descriptor.initialize,
              descriptor.entrypoint,
              ...descriptor.actions.map((action) => action.entrypoint),
              ...descriptor.operations.values,
            ]) {
              generation.validateOperation(
                library: descriptor.library,
                entrypoint: entrypoint,
              );
            }
            final registration = _register(
              point: mainContentContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => _mainContentHost.createContribution(
                extensions: _extensions,
                installation: installation,
                generation: generation,
                descriptor: descriptor,
                isActive: isActive,
                services: _sessionServices,
                presentationPreferences:
                    _sessionServices?.lifecycle?.presentationPreferences,
                capabilityRegistry: _backends?.registry,
                backends: _backends,
                readSetting: (id) => settings.read(installation, id).value,
              ),
            );
            final binding = _extensions
                .discover(mainContentContributions)
                .singleWhere(registration.owns);
            binding.onRetire(
              () => _mainContentHost.revokeContextualAccess(descriptor),
            );
            mainContents[descriptor] = binding;
            if (descriptor.displaySourceFileOperation != null) {
              _register(
                point: displaySourceFileContributions,
                id: descriptor.extensionId,
                contribution: (isActive) => _mainContentHost
                    .createSourceDisplayContribution(descriptor, isActive),
              );
            }
          case PreparedConsolePresentation():
            // Optional read-only hosting must not retire unrelated factual
            // presentation roles. No registration means opening is unavailable.
            if (descriptor.readOnly && _consoleHost == null) continue;
            generation.validateOperation(
              library: descriptor.library,
              entrypoint: descriptor.entrypoint,
            );
            for (final action in descriptor.actions) {
              generation.validateOperation(
                library: descriptor.library,
                entrypoint: action.entrypoint,
              );
            }
            final host = _consoleHost;
            if (host == null) {
              throw StateError('Console hosting is unavailable.');
            }
            final registration = _register(
              point: consoleContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => host.createContribution(
                installation: installation,
                generation: generation,
                descriptor: descriptor,
                isActive: isActive,
              ),
            );
            consoles[descriptor] = _extensions
                .discover(consoleContributions)
                .singleWhere(registration.owns);
          case PreparedTaskBrowserPresentation():
            _register(
              point: taskBrowserContributions,
              id: descriptor.extensionId,
              contribution: (isActive) {
                late final TaskBrowserContribution contribution;
                contribution = TaskBrowserContribution(
                  displayName: descriptor.displayName,
                  createPresentation: (project) {
                    _requireActive(isActive);
                    final host = _taskBrowserHost;
                    if (host == null) {
                      throw StateError('Task Browser hosting is unavailable.');
                    }
                    return host.createPresentation(
                      generation: generation,
                      contribution: contribution,
                      descriptor: descriptor,
                      project: project,
                      isActive: isActive,
                    );
                  },
                );
                return contribution;
              },
            );
          case PreparedToolActivityPresentation():
            Widget create(
              ToolActivityInspectionSource source,
              String entrypoint,
              bool Function() isActive, {
              required bool inspection,
            }) {
              _requireActive(isActive);
              return generation.createPresentation(
                library: descriptor.library,
                entrypoint: entrypoint,
                key: ObjectKey(source),
                createBridge: () {
                  final facts = ToolActivityInspectionBridge(
                    source: source,
                    isActive: isActive,
                  );
                  if (!inspection) return facts;
                  void validate() => _requireActive(isActive);
                  OwningBackendChannel? backend;
                  // Backend observation is optional: retain canonical facts when
                  // its exact owner is absent or has already retired.
                  if (descriptor.backendServices.isNotEmpty) {
                    try {
                      backend = _backends
                          ?.backendForInstallation(installation)
                          ?.openPresentationChannel(
                            backendServices: descriptor.backendServices,
                            validatePresentation: validate,
                          );
                    } on Object {
                      backend = null;
                    }
                  }
                  validate();
                  return PreparedFrontendBridges([
                    facts,
                    if (backend != null)
                      OwningBackendBridge.channel(
                        backend,
                        validateBinding: validate,
                      )
                    else
                      OwningBackendBridge(
                        channels: const {},
                        validateBinding: validate,
                      ),
                    TerminalProjectionBridge(isActive: isActive),
                    if (_consoleHost case final host?
                        when descriptor.consoleExtensions.isNotEmpty)
                      host.createOpeningBridge(
                        installation: installation,
                        generation: generation,
                        sessionId: source.sessionId,
                        consoleExtensions: descriptor.consoleExtensions,
                        isActive: isActive,
                      )
                    else
                      ConsoleBridge(isActive: isActive),
                  ]);
                },
              );
            }

            _register(
              point: toolActivityInspectionContributions,
              id: descriptor.inspectionExtensionId,
              contribution: (isActive) => ToolActivityInspectionContribution(
                toolId: descriptor.toolId,
                createPresentation: (source) => create(
                  source,
                  descriptor.inspectionEntrypoint,
                  isActive,
                  inspection: true,
                ),
              ),
            );
            _register(
              point: toolActivityCompactPresentationContributions,
              id: descriptor.compactExtensionId,
              contribution: (isActive) =>
                  ToolActivityCompactPresentationContribution(
                    toolId: descriptor.toolId,
                    createPresentation: (source) => create(
                      source,
                      descriptor.compactEntrypoint,
                      isActive,
                      inspection: false,
                    ),
                  ),
            );
          case PreparedSessionContentInspection():
            late final ExtensionBinding<SessionContentInspectionContribution>
            binding;
            final registration = _register(
              point: sessionContentInspectionContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => SessionContentInspectionContribution(
                kind: SessionContentKind(descriptor.contentKind),
                createPresentation: (context) {
                  void validate() {
                    _requireActive(isActive);
                    if (!context.isActive) {
                      throw StateError(
                        'Session content Inspection is unavailable.',
                      );
                    }
                  }

                  validate();
                  OwningBackendChannel? backend;
                  // Capture absence too, once per card, never on remount. These
                  // declared services must be retrieval-only; the allowlist is
                  // service-scoped and does not enforce method semantics.
                  if (descriptor.backendServices.isNotEmpty) {
                    try {
                      backend = _backends
                          ?.backendForInstallation(installation)
                          ?.openPresentationChannel(
                            backendServices: descriptor.backendServices,
                            validatePresentation: validate,
                          );
                    } on Object {
                      backend = null;
                    }
                  }
                  validate();
                  return generation.createPresentation(
                    library: descriptor.library,
                    entrypoint: descriptor.entrypoint,
                    key: ObjectKey(context),
                    createBridge: () {
                      OwningBackendBridge? owning;
                      VoidCallback? detach;
                      final facts = SessionContentInspectionBridge(
                        context: context,
                        isActive: isActive,
                        onInvalidate: () {
                          detach?.call();
                          owning?.invalidate();
                        },
                      );
                      try {
                        final backendBridge = switch (backend) {
                          final captured? => OwningBackendBridge.channel(
                            captured,
                            validateBinding: facts.validate,
                          ),
                          null => OwningBackendBridge(
                            channels: const {},
                            validateBinding: facts.validate,
                          ),
                        };
                        owning = backendBridge;
                        detach = binding.onRetire(facts.invalidate);
                        facts.validate();
                        return PreparedFrontendBridges([facts, backendBridge]);
                      } on Object {
                        facts.invalidate();
                        rethrow;
                      }
                    },
                  );
                },
              ),
            );
            binding = _extensions
                .discover(sessionContentInspectionContributions)
                .singleWhere(registration.owns);
          case PreparedModelNativeActivityPresentation():
            Widget create(
              ModelNativePresentation presentation,
              String entrypoint,
              bool Function() isActive,
            ) {
              _requireActive(isActive);
              return generation.createPresentation(
                library: descriptor.library,
                entrypoint: entrypoint,
                key: ObjectKey(presentation),
                createBridge: () => ModelNativeActivityBridge(
                  presentation: presentation,
                  isActive: isActive,
                ),
              );
            }

            _register(
              point: modelNativeActivityPresentationContributions,
              id: descriptor.inspectionExtensionId,
              contribution: (isActive) =>
                  ModelNativeActivityPresentationContribution(
                    presentationKind: descriptor.presentationKind,
                    createInspection: (presentation) => create(
                      presentation,
                      descriptor.inspectionEntrypoint,
                      isActive,
                    ),
                  ),
            );
            _register(
              point: modelNativeActivityCompactPresentationContributions,
              id: descriptor.compactExtensionId,
              contribution: (isActive) =>
                  ModelNativeActivityCompactPresentationContribution(
                    presentationKind: descriptor.presentationKind,
                    createPresentation: (presentation) => create(
                      presentation,
                      descriptor.compactEntrypoint,
                      isActive,
                    ),
                  ),
            );
        }
      }
      for (final descriptor in component.extensions) {
        if (_closed) return;
        switch (descriptor) {
          case PreparedSettingsFormBehaviorExtension():
            _register(
              point: settingsFormBehaviorContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => SettingsFormBehaviorContribution(
                evaluate: (values, contexts, changedField) {
                  _requireActive(isActive);
                  return evaluateSettingsFormBehavior(
                    generation,
                    descriptor,
                    values,
                    contexts,
                    changedField,
                  );
                },
              ),
            );
          case PreparedConsoleActionCommandExtension():
            final binding = consoles[consoleTargets[descriptor]]!;
            final registration = _register(
              point: commandContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => _consoleHost!.createActionCommand(
                installation: installation,
                generation: generation,
                descriptor: descriptor,
                owner: binding,
                isActive: isActive,
              ),
            );
            _dependOn(binding, registration);
          case PreparedMainContentActionCommandExtension():
            final binding = mainContents[mainContentTargets[descriptor]]!;
            final registration = _register(
              point: commandContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => _mainContentHost.createActionCommand(
                installation: installation,
                generation: generation,
                descriptor: descriptor,
                owner: binding,
                isActive: isActive,
              ),
            );
            _dependOn(binding, registration);
          case PreparedMainContentVisibilityCommandExtension():
            final binding = mainContents[visibilityTargets[descriptor]]!;
            final registration = _register(
              point: commandContributions,
              id: descriptor.extensionId,
              contribution: (isActive) =>
                  _mainContentHost.createVisibilityCommand(
                    installation: installation,
                    generation: generation,
                    descriptor: descriptor,
                    owner: binding,
                    isActive: isActive,
                  ),
            );
            _dependOn(binding, registration);
          case PreparedSessionCommandExtension():
            late final PreparedSessionCommand command;
            final registration = _register(
              point: commandContributions,
              id: descriptor.extensionId,
              contribution: (isActive) {
                command = PreparedSessionCommand(
                  installation: installation,
                  generation: generation,
                  descriptor: descriptor,
                  sessionContext: _sessionContext,
                  showFeedback: _showCommandFeedback,
                  backends: _backends,
                  isRegistered: isActive,
                );
                _sessionCommands.add(command);
                return command.contribution;
              },
            );
            _extensions
                .discover(commandContributions)
                .singleWhere(registration.owns)
                .onRetire(command.retireRegistration);
          case PreparedCommandExtension():
            _register(
              point: commandContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => CommandContribution(
                id: descriptor.commandId,
                label: descriptor.label,
                availability: () => isActive()
                    ? CommandAvailability.enabled
                    : CommandAvailability.disabled,
                invoke: () {
                  _requireActive(isActive);
                  return generation.invoke<void>(
                    library: descriptor.library,
                    entrypoint: descriptor.entrypoint,
                    createBridge: () => PreparedFrontendBridges(const []),
                    decodeResult: (value) {
                      if (value != null && value is! $null) {
                        throw const FormatException(
                          'A prepared Command must return void or null.',
                        );
                      }
                    },
                  );
                },
              ),
            );
          case PreparedProjectSelectorExtension():
            _register(
              point: projectSelectorContributions,
              id: descriptor.extensionId,
              contribution: (isActive) => ProjectSelectorContribution(
                displayName: descriptor.displayName,
                projectProviderId: descriptor.projectProviderId,
                selectProject: () async {
                  _requireActive(isActive);
                  late DirectoryPickerBridge bridge;
                  return generation.invoke<Uri?>(
                    library: descriptor.library,
                    entrypoint: descriptor.entrypoint,
                    createBridge: () =>
                        bridge = DirectoryPickerBridge(isActive: isActive),
                    decodeResult: (value) {
                      _requireActive(isActive);
                      bridge.validateResult();
                      final String? text = switch (value) {
                        null || $null() => null,
                        String() => value,
                        $String() => value.$value,
                        _ => throw const FormatException(
                          'A Project selector must return a URI string or null.',
                        ),
                      };
                      if (text == null) return null;
                      if (text.isEmpty || text.length > 16384) {
                        throw const FormatException(
                          'A Project selector must return a URI string or null.',
                        );
                      }
                      final uri = Uri.parse(text);
                      if (!uri.hasScheme ||
                          text.contains(RegExp(r'[\x00-\x20\x7f]')) ||
                          text.contains(RegExp(r'%(?![0-9a-fA-F]{2})'))) {
                        throw const FormatException(
                          'Invalid selected Project URI.',
                        );
                      }
                      return uri;
                    },
                  );
                },
              ),
            );
        }
      }
      _state = InstalledFrontendState.active;
    } on Object catch (error) {
      _failure = error;
      _state = InstalledFrontendState.failed;
      // Roll back every acquired registration before invalidating any view.
      try {
        await _release();
      } on Object {
        // Keep the activation failure primary. close reports cleanup failure.
      }
    }
  }

  void _registerSettingsFieldEditor(
    PreparedFrontend generation,
    PreparedSettingsFieldEditorPresentation descriptor,
  ) {
    if (!ContributedRecordFieldEditor(
      descriptor.extensionId,
    ).isOwnedBy(installation.metadata.id)) {
      throw const FormatException(
        'Field editor must be in the installation namespace.',
      );
    }
    generation.validateOperation(
      library: descriptor.library,
      entrypoint: descriptor.entrypoint,
    );
    late final ExtensionBinding<SettingsFieldEditorContribution> binding;
    final registration = _register(
      point: settingsFieldEditorContributions,
      id: descriptor.extensionId,
      contribution: (isActive) => SettingsFieldEditorContribution(
        createPresentation: (draft) {
          bool available() => isActive() && generation.acceptsPresentations;
          _requireActive(available);
          return generation.createPresentation(
            library: descriptor.library,
            entrypoint: descriptor.entrypoint,
            key: ObjectKey(draft),
            createBridge: () => PreparedFrontendBridges([
              SettingsFieldEditorBridge(
                draft: draft,
                binding: binding,
                isActive: available,
              ),
              PresentationDialogBridge(),
              if (descriptor.associatedAccess.isNotEmpty)
                CapabilityAccessBridge(
                  registry: _backends?.registry,
                  // Observation is not permission to resolve or call a source.
                  capabilities: const [],
                  associatedAccess: descriptor.associatedAccess,
                  backendForProvider: _backends?.backendForProvider,
                  isActive: () => available() && draft.enabled,
                ),
            ]),
          );
        },
      ),
    );
    binding = _extensions
        .discover(settingsFieldEditorContributions)
        .singleWhere(registration.owns);
  }

  SessionAccessoryRecordObservation? _captureRecordObservation(
    PreparedSessionAccessoryPresentation descriptor,
  ) {
    final lookup = _presentationSettings;
    if (lookup == null || descriptor.observesRecordTypes.isEmpty) return null;
    try {
      final service = lookup();
      if (service == null) return null;
      // Discovery checked ownership. Also require the very same definitions
      // here: a second discovery of identical metadata is a different snapshot.
      final definitions = installation.recordsSchema!.definitions;
      final scope = descriptor.observesRecordTypes.toSet();
      for (final type in scope) {
        final observed = service.records.definition(type);
        if (!definitions.any((entry) => identical(entry, observed))) {
          return null;
        }
      }
      return (
        isCurrent: () => identical(lookup(), service),
        subscribe: (changed, closed) => service.observeRecordChanges(
          recordTypes: scope,
          onChanged: changed,
          onOwnerClosed: closed,
        ),
      );
    } on Object {
      // Missing Settings or an unavailable aggregate cannot grant access, but
      // neither prevents this accessory from presenting its other controls.
      return null;
    }
  }

  void _registerSessionAccessory(
    PreparedFrontend generation,
    PreparedSessionAccessoryPresentation descriptor,
  ) {
    final location = SessionAccessoryLocation.values.singleWhere(
      (location) => location.id == descriptor.location,
    );
    final mounted = <SessionAccessoryBridge, SessionAccessoryAccess>{};
    void revoke([SessionAccessoryAccess? access]) {
      for (final view in mounted.entries.toList()) {
        if (access == null || identical(access, view.value)) {
          view.key.invalidate();
        }
      }
    }

    final registration = _register(
      point: sessionAccessoryContributions,
      id: descriptor.extensionId,
      contribution: (isActive) => SessionAccessoryContribution(
        location: location,
        order: descriptor.order,
        detach: revoke,
        createPresentation: (access) {
          void validate() {
            if (!generation.acceptsPresentations ||
                !isActive() ||
                !access.isActive) {
              throw StateError('Session accessory is unavailable.');
            }
          }

          validate();
          final sessionId = access.session.id.value;
          final observation = _captureRecordObservation(descriptor);
          // Capture absence too. A later backend or remount cannot substitute a
          // different installation, configuration context, or generation.
          final channel = descriptor.backendServices.isEmpty
              ? null
              : _backends
                    ?.backendForInstallation(installation)
                    ?.openPresentationChannel(
                      backendServices: descriptor.backendServices,
                      validatePresentation: validate,
                    );
          return generation.createPresentation(
            library: descriptor.library,
            entrypoint: descriptor.entrypoint,
            key: ObjectKey(access),
            createBridge: () {
              validate();
              final owning = channel == null
                  ? OwningBackendBridge(
                      channels: const {},
                      validateBinding: validate,
                    )
                  : OwningBackendBridge.channel(
                      channel,
                      validateBinding: validate,
                    );
              late final SessionAccessoryBridge context;
              context = SessionAccessoryBridge(
                sessionId: sessionId,
                observation: observation,
                validateAccess: validate,
                onEnd: () {
                  mounted.remove(context);
                  owning.invalidate();
                },
              );
              mounted[context] = access;
              return PreparedFrontendBridges([context, owning]);
            },
          );
        },
      ),
    );
    _extensions
        .discover(sessionAccessoryContributions)
        .singleWhere(registration.owns)
        .onRetire(revoke);
  }

  ExtensionRegistration _register<T extends Object>({
    required ExtensionPoint<T> point,
    required ExtensionId id,
    required T Function(bool Function() isActive) contribution,
  }) {
    late final ExtensionRegistration registration;
    bool isActive() => !_closed && !registration.isClosed;
    registration = _extensions.register(
      point: point,
      id: id,
      value: contribution(isActive),
    );
    _registrations.add((point.value, id, registration));
    return registration;
  }

  static void _requireActive(bool Function() isActive) {
    if (!isActive()) {
      throw StateError('The prepared frontend contribution is retired.');
    }
  }

  void _dependOn(
    ExtensionBinding<Object> owner,
    ExtensionRegistration command,
  ) {
    _dependentCommands.add((owner, command));
    // Fence raw closure in the same turn, before a same-ID replacement can
    // register. Closing only the Command detaches this one-way dependency.
    final detach = owner.onRetire(() => unawaited(command.close()));
    _extensions
        .discover(commandContributions)
        .singleWhere(command.owns)
        .onRetire(detach);
  }

  /// Retires the captured point/ID registration, never a replacement binding.
  /// IDs are scoped to a point. A descriptor-derived display adapter is owned
  /// by its Main Content contribution; contextual Commands depend on their exact
  /// Main Content or Console registration, never the other way around.
  Future<void> retire<T extends Object>(
    ExtensionPoint<T> point,
    ExtensionId id,
  ) async {
    final ownsDisplay =
        point.value == mainContentContributions.value &&
        installation.frontend!.presentations.any(
          (descriptor) =>
              descriptor is PreparedMainContentPresentation &&
              descriptor.extensionId == id &&
              descriptor.displaySourceFileOperation != null,
        );
    final retiring = [
      for (final (registeredPoint, registeredId, registration)
          in _registrations)
        if (registeredId == id &&
            (registeredPoint == point.value ||
                (ownsDisplay &&
                    registeredPoint == displaySourceFileContributions.value)))
          registration,
    ];
    await Future.wait([
      for (final (owner, command) in _dependentCommands)
        if (retiring.any((registration) => registration.owns(owner)))
          command.close(),
      for (final registration in retiring) registration.close(),
    ]);
    if (point.value == mainContentContributions.value) {
      for (final descriptor in installation.frontend!.presentations) {
        if (descriptor is PreparedMainContentPresentation &&
            descriptor.extensionId == id) {
          _mainContentHost.retire(descriptor);
        }
      }
    }
  }

  void _stopSessionCommands() {
    for (final command in _sessionCommands) {
      command.close();
    }
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _state = InstalledFrontendState.closing;
    _stopSessionCommands();
    for (final descriptor in installation.frontend!.presentations) {
      if (descriptor is PreparedMainContentPresentation) {
        _mainContentHost.revokeContextualAccess(descriptor);
      }
    }
    return _closing = _close();
  }

  Future<void> _close() async {
    try {
      await _starting;
      await _release();
    } finally {
      _state = InstalledFrontendState.closed;
    }
  }

  Future<void> _release() => _releasing ??= _releaseResources();

  Future<void> _releaseResources() async {
    _stopSessionCommands();
    try {
      await Future.wait([
        for (final (_, _, registration) in _registrations.reversed)
          registration.close(),
      ]);
    } finally {
      await closeResources([
        () async => _generation?.invalidate(),
        for (final descriptor in installation.frontend!.presentations)
          if (descriptor is PreparedMainContentPresentation)
            () async => _mainContentHost.retire(descriptor),
      ]);
    }
  }
}
