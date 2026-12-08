import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/commands.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/widgets.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../core/application_plugin_bootstrap.dart';
import '../core/presentation_preference_key.dart';
import '../core/product_lifecycle.dart';
import '../core/resource_cleanup.dart';
import '../ui/main_content/main_content_controller.dart';
import '../ui/main_content/main_content_host.dart';
import 'capability_access_bridge.dart';
import 'code_editor_bridge.dart';
import 'contribution_bridge.dart';
import 'environment_access_bridge.dart';
import 'environment_capability_access_bridge.dart';
import 'environment_text_files.dart';
import 'main_content_bridge.dart';
import 'owning_backend_bridge.dart';
import 'prepared_frontend.dart';
import 'prepared_session_services.dart';
import 'rich_document_editor_bridge.dart';
import 'session_feedback_bridge.dart';
import 'session_presentation_lifecycle_bridge.dart';
import 'structured_bridge_data.dart';

part 'remembered_main_content_visibility.dart';

/// Safe host-owned reasons, never plugin exception text or an inferred hang.
enum ExitPreflightIssue { prolonged, unavailable }

/// Optional native resources selected once for an admitted pane. Each mounted
/// presentation receives a fresh bridge over that same captured owner.
final class PreparedMainContentPaneBinding {
  const PreparedMainContentPaneBinding({
    required this.createBridge,
    this.ready,
    this.requestFocus,
    this.release,
  });

  final PreparedFrontendBridge Function(bool Function() isActive) createBridge;
  final Future<void>? ready;
  final VoidCallback? requestFocus;
  final VoidCallback? release;
}

/// Prepared contribution hosting. Opt-in opaque data and native owners outlive
/// attachments; only ordinary views and admitted finite operations run eval.
final class PreparedMainContentHost {
  PreparedMainContentHost({
    this.createBinding,
    this.environmentRuntime,
    this.confirm,
    this.inspectSessionContent,
    MainContentActionCoordinator? actionCoordinator,
  }) : actionCoordinator = actionCoordinator ?? MainContentActionCoordinator();

  final MainContentActionCoordinator actionCoordinator;
  final EnvironmentRuntime? environmentRuntime;
  final Future<bool> Function(
    Map<String, Object?> request,
    Future<void> invalidated,
  )?
  confirm;
  final bool Function(
    Session session,
    SessionContentKind kind,
    SessionContentOccurrenceId occurrenceId,
  )?
  inspectSessionContent;
  final _metadata = Expando<(PreparedPluginInstallation, PreparedFrontend)>();
  final _singletons = <MainContentAccess, RememberedMainContentVisibility>{};
  final _departing = <Session>{};
  int _exitRevision = 0;
  final _sourceDisplays = Expando<PreparedMainContentPresentation>();
  final Map<PreparedMainContentPresentation, _RetainedMainContent> _retained =
      {};
  final Set<Future<Map<String, Object?>>> _operations = {};
  final Map<PreparedMainContentPresentation, Set<PreparedFrontendBridge>>
  _contextualAccess = {};
  bool _accepting = true;
  _ExitPreflight? _preflight;
  bool get _preflighting => _preflight != null;
  int _confirmations = 0;

  final PreparedMainContentPaneBinding? Function({
    required PreparedPluginInstallation installation,
    required PreparedMainContentPresentation descriptor,
    required Session session,
    required String paneId,
  })?
  createBinding;

  final Map<VoidCallback, Session> _releases = {};
  final Map<
    Object,
    (Session, bool Function(), SessionPresentationLifecycleBridge)
  >
  _lifecycles = {};
  bool _closed = false;
  Future<void>? _closing;

  MainContentContribution createContribution({
    required ExtensionRegistry extensions,
    required PreparedPluginInstallation installation,
    required PreparedFrontend generation,
    required PreparedMainContentPresentation descriptor,
    required bool Function() isActive,
    PreparedSessionServices? services,
    SessionPresentationPreferences? presentationPreferences,
    CapabilityRegistry? capabilityRegistry,
    ApplicationPluginBootstrap? backends,
    Object Function(String id)? readSetting,
  }) {
    final retained =
        descriptor.retainedData ||
            descriptor.actions.isNotEmpty ||
            descriptor.operations.isNotEmpty ||
            readSetting != null
        ? _retained[descriptor] = _RetainedMainContent(
            owner: RetainedContribution(),
            generation: generation,
            descriptor: descriptor,
            isActive: () => !_closed && isActive(),
            readSetting: readSetting,
          )
        : null;
    late final MainContentContribution contribution;
    contribution = MainContentContribution(
      order: descriptor.order,
      actions: [
        for (final action in descriptor.actions)
          MainContentAction(
            id: action.id,
            label: action.label,
            createPresentation: (access) {
              final attachment = retained?.attachment;
              if (attachment == null ||
                  !identical(attachment.access, access) ||
                  !access.isActive) {
                throw StateError('Contribution action is unavailable.');
              }
              return generation.createPresentation(
                key: UniqueKey(),
                library: descriptor.library,
                entrypoint: action.entrypoint,
                createBridge: () => PreparedFrontendBridges([
                  MainContentBridge(
                    context: attachment.context,
                    isActive: () => access.isActive && isActive(),
                  ),
                  _dataBridge(
                    retained!,
                    attachment,
                    isActive: () => access.isActive && isActive(),
                  ),
                  EnvironmentAccessBridge(
                    isActive: () => access.isActive && isActive(),
                  ),
                ]),
              );
            },
          ),
      ],
      detach: (access) {
        _singletons.remove(access);
        if (identical(retained?.attachment?.access, access)) {
          retained!.attachment = null;
        }
      },
      attach: (access) async {
        bool available() => !_closed && isActive() && access.isActive;
        void validate() {
          if (!available()) {
            throw StateError('Main Content attachment is retired.');
          }
        }

        final session = access.session;
        final context = _contextForSession(session);
        late final _MainContentAttachment attachment;

        final singleton = descriptor.rememberedVisibility;
        Object open(String id, String title, bool canClose) {
          validate();
          if (access.panes.any((pane) => pane.id == id)) {
            throw ArgumentError.value(id, 'id', 'Duplicate Main Content pane.');
          }
          final info = MainContentPaneInfo(
            id: id,
            title: title,
            canClose: canClose,
          );
          final identity = Object();
          PreparedMainContentPaneBinding? binding;
          PreparedFrontendBridges? bridges;
          Future<bool>? ready;
          var released = false;
          bool paneActive() => !released && available();
          void release() {
            if (released) return;
            released = true;
            _releases.remove(release);
            _releaseAll([?bridges?.invalidate, ?binding?.release]);
          }

          try {
            try {
              binding = createBinding?.call(
                installation: installation,
                descriptor: descriptor,
                session: access.session,
                paneId: id,
              );
            } on Object {
              if (singleton == null) rethrow;
              // A construction failure does not rewrite committed visibility.
              access.open(
                MainContentPane(
                  id: id,
                  title: title,
                  createPresentation: () =>
                      const Text('Main Content presentation is unavailable.'),
                ),
              );
              return identity;
            }
            if (descriptor.nativeCodeEditor && retained != null) {
              if (binding != null) {
                throw StateError(
                  'A pane cannot have two native editor bindings.',
                );
              }
              final editor = retained.owner.editor(id);
              binding = PreparedMainContentPaneBinding(
                createBridge: (isActive) =>
                    CodeEditorBridge(editor: editor, isActive: isActive),
                requestFocus: editor.requestFocus,
              );
            }
            // Observe failure at admission, including panes never mounted. Keep
            // only readiness, not a diagnostic error or an evaluator callback.
            ready = binding?.ready?.then(
              (_) => true,
              onError: (Object _, StackTrace _) => false,
            );
            validate();
            // Metadata was validated before acquiring native resources. No eval
            // closure, widget, or return value survives initialization.
            final pane = MainContentPane(
              id: info.id,
              title: info.title,
              createPresentation: () {
                if (!paneActive()) {
                  throw StateError('Main Content pane is retired.');
                }
                Widget present() => generation.createPresentation(
                  key: ObjectKey(identity),
                  library: descriptor.library,
                  entrypoint: descriptor.entrypoint,
                  createBridge: () {
                    if (!paneActive()) {
                      throw StateError('Main Content pane is retired.');
                    }
                    bridges?.invalidate();
                    late final MainContentBridge collection;
                    collection = MainContentBridge(
                      access: access,
                      canManageCollection: singleton == null,
                      context: context,
                      isActive: paneActive,
                      open: open,
                      paneId: id,
                      resolveSourceDisplay: descriptor.canRequestSourceDisplay
                          ? () => _resolveSourceDisplay(extensions, access)
                          : null,
                      inspectSessionContent: descriptor.canInspectSessionContent
                          ? (kind, occurrenceId) {
                              final store = environmentRuntime?.store;
                              // Reversible admission gates must not latch the
                              // presentation's permanent liveness check false.
                              if (!collection.isActive ||
                                  _closed ||
                                  !_accepting ||
                                  _preflighting ||
                                  store == null ||
                                  !identical(
                                    store.session(session.id),
                                    session,
                                  )) {
                                return false;
                              }
                              return inspectSessionContent?.call(
                                    session,
                                    kind,
                                    occurrenceId,
                                  ) ??
                                  false;
                            }
                          : null,
                    );
                    final richEditor = descriptor.richDocumentEditor
                        ? RichDocumentEditorBridge(
                            isActive: () => collection.isActive,
                          )
                        : null;
                    late final SessionPresentationLifecycleBridge lifecycle;
                    lifecycle = SessionPresentationLifecycleBridge(
                      isActive: () => collection.isActive,
                      onInvalidate: () {
                        if (richEditor != null) {
                          final active = _contextualAccess[descriptor];
                          active?.remove(richEditor);
                          if (active?.isEmpty ?? false) {
                            _contextualAccess.remove(descriptor);
                          }
                        }
                        if (identical(_lifecycles[identity]?.$3, lifecycle)) {
                          _lifecycles.remove(identity);
                          // PreparedFrontend retains its inert display during exit;
                          // only that presentation may later discard its snapshots.
                          bridges = null;
                        }
                      },
                    );
                    late final EnvironmentCapabilityAccessBridge contextual;
                    contextual = EnvironmentCapabilityAccessBridge(
                      session: access.session,
                      environmentRuntime: environmentRuntime,
                      backends: backends,
                      capabilities: descriptor.environmentReadCapabilities,
                      bufferedProcessCapabilities:
                          descriptor.environmentBufferedProcessCapabilities,
                      isActive: () => collection.isActive,
                      onInvalidate: () {
                        final active = _contextualAccess[descriptor];
                        active?.remove(contextual);
                        if (active?.isEmpty ?? false) {
                          _contextualAccess.remove(descriptor);
                        }
                      },
                    );
                    (_contextualAccess[descriptor] ??= {}).add(contextual);
                    if (richEditor != null) {
                      _contextualAccess[descriptor]!.add(richEditor);
                    }
                    final acquired = <PreparedFrontendBridge>[
                      collection,
                      lifecycle,
                      contextual,
                      ?richEditor,
                      CapabilityAccessBridge(
                        registry: capabilityRegistry,
                        capabilities: descriptor.capabilities,
                        isActive: () => collection.isActive,
                      ),
                      EnvironmentAccessBridge(isActive: paneActive),
                      if (descriptor.sessionFeedback && services == null)
                        SessionFeedbackBridge(),
                      if (retained != null)
                        _dataBridge(retained, attachment, isActive: paneActive),
                    ];
                    try {
                      if (descriptor.sessionExecution ||
                          (descriptor.sessionFeedback && services != null) ||
                          descriptor.backendServices.isNotEmpty ||
                          descriptor.strategyAffinity ==
                              PreparedStrategyAffinity.owningBackend ||
                          (descriptor.optionalBackendServices.isNotEmpty &&
                              services != null)) {
                        if (services == null) {
                          throw StateError(
                            'Prepared Session services are unavailable.',
                          );
                        }
                        final view = extensions
                            .discover(mainContentContributions)
                            .singleWhere(
                              (view) =>
                                  view.id == descriptor.extensionId &&
                                  identical(view.value, contribution),
                            );
                        // Freeze service display before revoking the collection
                        // liveness on which its captured authority depends.
                        acquired.insert(
                          0,
                          services.bind(
                            view,
                            session: access.session,
                            isActive: () => collection.isActive,
                            onOwningStrategyBound:
                                collection.allowSessionAccessoryPlacement,
                          ),
                        );
                      } else if (descriptor
                          .optionalBackendServices
                          .isNotEmpty) {
                        acquired.add(
                          OwningBackendBridge(
                            channels: const {},
                            validateBinding: () {
                              if (!collection.isActive) {
                                throw StateError(
                                  'Main Content pane is retired.',
                                );
                              }
                            },
                          ),
                        );
                      }
                      if (binding case final native?) {
                        acquired.add(
                          native.createBridge(() => collection.isActive),
                        );
                      }
                      _lifecycles[identity] = (
                        access.session,
                        paneActive,
                        lifecycle,
                      );
                      return bridges = PreparedFrontendBridges(acquired);
                    } on Object {
                      try {
                        _releaseAll([
                          for (final bridge in acquired.reversed)
                            bridge.invalidate,
                        ]);
                      } on Object {
                        // Preserve the construction failure after rollback.
                      }
                      rethrow;
                    }
                  },
                );
                Widget buildContent() {
                  if (ready == null) return present();
                  return FutureBuilder<bool>(
                    future: ready,
                    builder: (context, snapshot) {
                      if (!paneActive() || snapshot.data == false) {
                        return const Text('Frontend unavailable.');
                      }
                      if (snapshot.data != true) return const SizedBox.shrink();
                      return present();
                    },
                  );
                }

                final content = buildContent();
                if (singleton == null) return content;
                return _singletons[access]!._gateInput(content);
              },
              onClose: canClose
                  ? () {
                      if (!paneActive()) return;
                      final close = descriptor.closeOperation;
                      if (close != null && retained != null) {
                        _invoke(retained, attachment, close, {
                          'id': id,
                        }).ignore();
                      } else {
                        access.remove(id);
                      }
                    }
                  : null,
              requestFocus: binding?.requestFocus == null
                  ? null
                  : () {
                      if (paneActive()) binding!.requestFocus!();
                    },
              release: release,
            );
            _releases[release] = access.session;
            access.open(pane);
            return identity;
          } on Object {
            try {
              release();
            } on Object {
              // Preserve the admission failure after releasing its resources.
            }
            rethrow;
          }
        }

        Future<void> initialize() async {
          if (!available()) return;
          await generation.invoke<void>(
            library: descriptor.library,
            entrypoint: descriptor.initialize!,
            createBridge: () => PreparedFrontendBridges([
              MainContentBridge(
                access: access,
                context: context,
                isActive: available,
                open: open,
              ),
              EnvironmentAccessBridge(isActive: available),
              if (retained != null)
                _dataBridge(retained, attachment, isActive: available),
            ]),
            decodeResult: (value) {
              validate();
              if (value != null && value is! $null) {
                throw const FormatException(
                  'Main Content initialization returns void.',
                );
              }
            },
          );
        }

        attachment = _MainContentAttachment(
          access: access,
          context: context,
          initialize: initialize,
        );
        if (retained != null) retained.attachment = attachment;
        validate();
        if (singleton == null) {
          await initialize();
          return;
        }
        if (!_accepting || !generation.acceptsPresentations) {
          throw StateError('Main Content attachment is retiring.');
        }
        final key = PresentationPreferenceKey(
          descriptor.extensionId.value,
          'visible',
        );
        final bool visible;
        if (presentationPreferences == null) {
          throw const RememberedVisibilityUnavailable();
        }
        try {
          visible =
              presentationPreferences.readBool(session, key) ??
              singleton.defaultVisible;
        } on Object {
          throw const RememberedVisibilityUnavailable();
        }
        final state = _singletons[access] = RememberedMainContentVisibility._(
          this,
          access,
          session,
          () => generation.acceptsPresentations && available(),
          () => open(singleton.paneId, singleton.title, false),
          () => access.remove(singleton.paneId),
          (visible) => presentationPreferences.writeBool(session, key, visible),
        );
        if (visible) state._pane = state._open();
      },
    );
    _metadata[contribution] = (installation, generation);
    services?.registerMetadata(contribution, installation, descriptor);
    return contribution;
  }

  /// Captures an exact window attachment; the returned operation never retargets.
  RememberedMainContentVisibility? visibilityFor(
    ExtensionBinding<MainContentContribution> owner,
  ) => _singletons[actionCoordinator.attached(owner)];

  void _validateCommandOwner(
    ExtensionBinding<MainContentContribution> owner,
    ExtensionId targetId,
    PreparedPluginInstallation installation,
    PreparedFrontend generation,
  ) {
    final metadata = _metadata[owner.value];
    if (metadata == null ||
        !identical(metadata.$1, installation) ||
        !identical(metadata.$2, generation) ||
        owner.id != targetId) {
      throw StateError('The Main Content Command target is unavailable.');
    }
  }

  CommandContribution createVisibilityCommand({
    required PreparedPluginInstallation installation,
    required PreparedFrontend generation,
    required PreparedMainContentVisibilityCommandExtension descriptor,
    required ExtensionBinding<MainContentContribution> owner,
    required bool Function() isActive,
  }) {
    _validateCommandOwner(
      owner,
      descriptor.mainContentExtensionId,
      installation,
      generation,
    );
    CommandAvailability availability() {
      if (_closed || !isActive() || !actionCoordinator.hasSession) {
        return CommandAvailability.hidden;
      }
      try {
        owner.validate();
      } on StaleExtensionBinding {
        return CommandAvailability.hidden;
      }
      return visibilityFor(owner)?.canChange == true
          ? CommandAvailability.enabled
          : CommandAvailability.disabled;
    }

    return CommandContribution(
      id: descriptor.commandId,
      label: descriptor.label,
      availability: availability,
      availabilityChanges: actionCoordinator.availabilityChanges,
      invoke: () {
        final capture = visibilityFor(owner);
        if (!isActive() || capture == null || !capture.canChange) {
          throw CommandUnavailable(descriptor.commandId);
        }
        return capture._toggle(isActive);
      },
    );
  }

  /// Delegates to the mounted input host using the captured sibling, not IDs.
  CommandContribution createActionCommand({
    required PreparedPluginInstallation installation,
    required PreparedFrontend generation,
    required PreparedMainContentActionCommandExtension descriptor,
    required ExtensionBinding<MainContentContribution> owner,
    required bool Function() isActive,
  }) {
    _validateCommandOwner(
      owner,
      descriptor.mainContentExtensionId,
      installation,
      generation,
    );
    final action = owner.value.actions.singleWhere(
      (action) => action.id == descriptor.actionId,
    );
    CommandAvailability availability() {
      if (_closed || !isActive()) return CommandAvailability.hidden;
      try {
        owner.validate();
      } on StaleExtensionBinding {
        return CommandAvailability.hidden;
      }
      if (!actionCoordinator.hasSession) return CommandAvailability.hidden;
      return actionCoordinator.canOpen(owner, action)
          ? CommandAvailability.enabled
          : CommandAvailability.disabled;
    }

    return CommandContribution(
      id: descriptor.commandId,
      label: action.label,
      availability: availability,
      invoke: () {
        if (availability() != CommandAvailability.enabled) {
          throw CommandUnavailable(descriptor.commandId);
        }
        actionCoordinator.open(owner, action);
      },
    );
  }

  ContributionBridge _dataBridge(
    _RetainedMainContent retained,
    _MainContentAttachment attachment, {
    required bool Function() isActive,
  }) => ContributionBridge(
    owner: retained.owner,
    isActive: () => retained.isActive() && isActive(),
    nativeCodeEditor: retained.descriptor.nativeCodeEditor,
    retainedData: retained.descriptor.retainedData,
    readSetting: retained.readSetting,
    invoke: (operation, arguments) =>
        _invoke(retained, attachment, operation, arguments),
  );

  Map<String, Object?> _contextForSession(Session session) {
    final store = environmentRuntime?.store;
    if (store != null && !identical(store.session(session.id), session)) {
      throw StateError('Main Content context requires the canonical Session.');
    }
    return Map.unmodifiable({
      'sessionId': session.id.value,
      'strategyId': session.strategyId.value,
      'taskId': session.taskId.value,
      if (store != null)
        'environmentKey': store
            .requireSessionAuthority(session.id)
            .environmentId
            .value,
    });
  }

  ExtensionBinding<DisplaySourceFileContribution> _resolveSourceDisplay(
    ExtensionRegistry extensions,
    MainContentAccess origin,
  ) {
    final store = environmentRuntime?.store;
    if (!_accepting ||
        _preflighting ||
        _closed ||
        !origin.isActive ||
        store == null ||
        !identical(store.session(origin.session.id), origin.session)) {
      throw const DisplaySourceFileUnavailable();
    }
    store.requireSessionAuthority(origin.session.id);
    final binding = DisplaySourceFileResolver(extensions).resolve();
    final descriptor = _sourceDisplays[binding.value];
    if (descriptor != null) {
      final target = _retained[descriptor]?.attachment;
      if (target == null ||
          !target.access.isActive ||
          !identical(target.access.session, origin.session)) {
        throw const DisplaySourceFileUnavailable();
      }
    }
    return binding;
  }

  /// The adapter captures its own approved attachment. Native metadata lets a
  /// prepared consumer reject a foreign attachment before invoking the resolver's
  /// exact binding; no Session selector crosses the interpreted API.
  DisplaySourceFileContribution createSourceDisplayContribution(
    PreparedMainContentPresentation descriptor,
    bool Function() isActive,
  ) {
    final contribution = DisplaySourceFileContribution(
      display: (relativePath) {
        final retained = _retained[descriptor];
        final attachment = retained?.attachment;
        final operation = descriptor.displaySourceFileOperation;
        if (!isActive() ||
            retained == null ||
            attachment == null ||
            operation == null) {
          throw const DisplaySourceFileUnavailable();
        }
        return _invoke(
          retained,
          attachment,
          operation,
          {'path': relativePath},
          canPresent: () =>
              isActive() && identical(retained.attachment, attachment),
        );
      },
    );
    _sourceDisplays[contribution] = descriptor;
    return contribution;
  }

  Future<Map<String, Object?>> _invoke(
    _RetainedMainContent retained,
    _MainContentAttachment? attachment,
    String operation,
    Map<String, Object?> arguments, {
    _ExitPreflight? preflight,
    bool Function()? canPresent,
  }) {
    if (!_accepting ||
        (_preflighting && preflight == null) ||
        (preflight != null && !preflight.checking) ||
        !retained.isActive() ||
        (preflight == null &&
            (attachment == null || !attachment.access.isActive))) {
      return Future.error(StateError('Contribution operation is unavailable.'));
    }
    final entrypoint = retained.descriptor.operations[operation];
    if (entrypoint == null) {
      return Future.error(StateError('Undeclared contribution operation.'));
    }
    // Everything below is captured before eval can suspend. Presentation
    // departure does not revoke this finite operation's retained owner access.
    final context = attachment?.context ?? const <String, Object?>{};
    CapturedEnvironmentTextFiles? files;
    final runtime = environmentRuntime;
    if (retained.descriptor.environmentTextFiles &&
        attachment != null &&
        runtime != null) {
      try {
        files = CapturedEnvironmentTextFiles(
          session: attachment.access.session,
          environmentRuntime: runtime,
        );
        if (files.environmentKey != context['environmentKey']) {
          throw StateError(
            'The captured Session Environment association changed.',
          );
        }
      } on Object catch (error, stack) {
        return Future.error(error, stack);
      }
    }
    final capturedArguments =
        copyStructuredBridgeData(arguments) as Map<String, Object?>;
    bool available() => retained.isActive() && (preflight?.checking ?? true);
    late final Future<Map<String, Object?>> pending;
    pending = retained.generation
        .invoke<Map<String, Object?>>(
          library: retained.descriptor.library,
          entrypoint: entrypoint,
          accessEnded: preflight?.ended.future,
          createBridge: () => PreparedFrontendBridges([
            MainContentBridge(context: context, isActive: available),
            ContributionBridge(
              owner: retained.owner,
              isActive: available,
              arguments: capturedArguments,
              nativeCodeEditor: retained.descriptor.nativeCodeEditor,
              retainedData: retained.descriptor.retainedData,
              readSetting: retained.readSetting,
              confirm: _confirmOperation,
            ),
            EnvironmentAccessBridge(files: files, isActive: available),
          ]),
          decodeResult: (value) {
            if (!available()) {
              throw StateError(
                'Contribution owner retired during the operation.',
              );
            }
            return copyStructuredBridgeData(value) as Map<String, Object?>;
          },
        )
        .then((result) async {
          // Exit advice does not reconcile panes. A refresh would grant a new
          // initializer attachment authority beyond this check's lifetime.
          if (preflight != null) return result;
          final current = retained.attachment;
          if (current != null &&
              current.access.isActive &&
              retained.isActive() &&
              (canPresent?.call() ?? true)) {
            try {
              await current.refresh();
            } on Object {
              // View departure/failure cannot revoke the retained acknowledgement.
            }
            final focus = result['focus'];
            if (focus is String &&
                current.access.isActive &&
                (canPresent?.call() ?? true) &&
                current.context['environmentKey'] ==
                    context['environmentKey'] &&
                current.access.panes.any((pane) => pane.id == focus)) {
              current.access.focus(focus, keyboardFocus: true);
            }
          }
          return result;
        })
        .whenComplete(() => _operations.remove(pending));
    _operations.add(pending);
    return pending;
  }

  Future<bool> _confirmOperation(
    Map<String, Object?> request,
    Future<void> invalidated,
  ) async {
    var live = true;
    final retired = invalidated.then((_) => live = false);
    // An ordinary admitted operation may reach confirmation after recovery was
    // offered. Do not stack it over recovery or the final active-work decision.
    while (true) {
      final attempt = _preflight;
      if (attempt == null || attempt.checking) break;
      final mayResume = await Future.any([attempt.finished.future, retired]);
      if (!mayResume) return false;
    }
    if (!live || !_accepting || _closed) return false;
    _confirmations++;
    _preflight?.waitForHuman(true);
    try {
      return await Future.any([
        Future<bool>.sync(() => confirm?.call(request, invalidated) ?? false),
        retired,
      ]);
    } finally {
      _confirmations--;
      _preflight?.waitForHuman(_confirmations != 0);
    }
  }

  /// Reversible opt-in preflight, before frontend or execution shutdown. Hidden
  /// collections are checked by fresh operations without mounting their views.
  Future<bool> prepareToExit({
    Future<bool> Function()? confirmActiveWork,
    Duration waitingThreshold = const Duration(seconds: 5),
    Future<bool> Function(ExitPreflightIssue issue)? confirmIncomplete,
  }) async {
    if (_preflighting || !_accepting || _closed) return false;
    _exitRevision++;
    final attempt = _preflight = _ExitPreflight(waitingThreshold);
    actionCoordinator.invalidateAvailability();
    attempt.waitForHuman(_confirmations != 0);
    var accepted = false;
    try {
      // Observe the entire continuation, even when an incomplete check wins.
      unawaited(_checkExit(attempt));
      final result = await attempt.result.future;
      if (result == _ExitCheck.rejected || result == _ExitCheck.cancelled) {
        return false;
      }
      if (result != _ExitCheck.accepted) {
        final proceed = await attempt.decide(
          () =>
              confirmIncomplete?.call(
                result == _ExitCheck.prolonged
                    ? ExitPreflightIssue.prolonged
                    : ExitPreflightIssue.unavailable,
              ) ??
              false,
        );
        if (!proceed) return false;
      }
      // Keep the reversible finite-operation gate through the host's final
      // active-work decision, so new Save/Close work cannot bypass preflight.
      accepted = await attempt.decide(() => confirmActiveWork?.call() ?? true);
      return accepted;
    } on Object {
      return false;
    } finally {
      attempt.cancel();
      if (identical(_preflight, attempt)) _preflight = null;
      actionCoordinator.invalidateAvailability();
      attempt.finished.complete(!accepted && !_closed && _accepting);
    }
  }

  Future<void> _checkExit(_ExitPreflight attempt) async {
    try {
      // Include target settlement in the existing bounded, reversible check,
      // never in the irreversible shutdown drain. Exit fences its hide commit.
      for (final pending in [
        for (final state in _singletons.values)
          if (state._live()) ?state._preparing,
      ]) {
        await Future.any([pending, attempt.ended.future]);
        if (!attempt.checking) return;
      }
      await drainOperations();
      if (!attempt.checking) return;
      final participants = _retained.values
          .where(
            (retained) =>
                retained.descriptor.exitOperation != null &&
                retained.isActive(),
          )
          .toList();
      attempt.participants.addAll(participants);
      for (final retained in participants) {
        if (!attempt.checking) return;
        final result = await _invoke(
          retained,
          null,
          retained.descriptor.exitOperation!,
          const {},
          preflight: attempt,
        );
        if (!attempt.checking) return;
        if (result['accepted'] == false) {
          attempt.finishChecks(_ExitCheck.rejected);
          return;
        }
        if (result['accepted'] != true) {
          attempt.finishChecks(_ExitCheck.unavailable);
          return;
        }
      }
      // Startup/registration changes must not turn an unconsulted participant
      // into accepted advice. A later attempt captures the fresh cohort.
      if (_retained.values.any(
        (retained) =>
            retained.descriptor.exitOperation != null &&
            retained.isActive() &&
            !attempt.participants.contains(retained),
      )) {
        attempt.finishChecks(_ExitCheck.unavailable);
        return;
      }
      attempt.finishChecks(_ExitCheck.accepted);
    } on Object {
      attempt.finishChecks(_ExitCheck.unavailable);
    }
  }

  /// Forced application disposal is not a user decision or accepted exit.
  void cancelExitPreflight() => _preflight?.cancel();

  Future<void> drainOperations() async {
    while (_operations.isNotEmpty) {
      await Future.wait([
        for (final operation in _operations.toList())
          operation.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      ]);
    }
  }

  Future<void> stopOperations() {
    _accepting = false;
    actionCoordinator.invalidateAvailability();
    cancelExitPreflight();
    return drainOperations();
  }

  void retire(PreparedMainContentPresentation descriptor) {
    revokeContextualAccess(descriptor);
    final retained = _retained.remove(descriptor);
    if (retained == null) return;
    if (_preflight?.participants.contains(retained) ?? false) {
      _preflight!.finishChecks(_ExitCheck.unavailable);
    }
    retained.attachment = null;
    retained.owner.dispose();
  }

  /// Revokes pane-only contextual authority and owned rich editors before
  /// asynchronous frontend registration/view cleanup.
  void revokeContextualAccess(PreparedMainContentPresentation descriptor) {
    for (final bridge in _contextualAccess.remove(descriptor) ?? const {}) {
      bridge.invalidate();
    }
  }

  /// Settle only hooks belonging to currently mounted contributed panes. A
  /// rejected hook leaves every pane live so the user can repair and retry.
  Future<void> prepareToDeactivate(Session session) async {
    if (_singletons.values.any(
          (state) =>
              identical(state._session, session) &&
              state._pending.value &&
              state._live(),
        ) ||
        !_departing.add(session)) {
      throw StateError('Session presentation preparation is already pending.');
    }
    actionCoordinator.invalidateAvailability();
    try {
      final cohort = {
        for (final entry in _lifecycles.entries)
          if (identical(entry.value.$1, session) && entry.value.$2())
            entry.key: entry.value,
      };
      for (final entry in cohort.entries) {
        final (owner, isActive, lifecycle) = entry.value;
        if (identical(owner, session) &&
            identical(_lifecycles[entry.key]?.$3, lifecycle) &&
            isActive()) {
          await lifecycle.prepareToDeactivate();
        }
      }
      if (_lifecycles.entries.any(
        (entry) =>
            identical(entry.value.$1, session) &&
            entry.value.$2() &&
            !identical(cohort[entry.key]?.$3, entry.value.$3),
      )) {
        throw StateError(
          'The workbench presentations changed during settlement.',
        );
      }
    } finally {
      _departing.remove(session);
      actionCoordinator.invalidateAvailability();
    }
  }

  void unbind(Session session) {
    _singletons.removeWhere((_, state) => identical(state._session, session));
    for (final retained in _retained.values) {
      final access = retained.attachment?.access;
      if (access != null &&
          (!access.isActive || identical(access.session, session))) {
        retained.attachment = null;
      }
    }
    _releaseAll([
      for (final entry in _releases.entries.toList())
        if (identical(entry.value, session)) entry.key,
    ]);
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _singletons.clear();
    actionCoordinator.close();
    cancelExitPreflight();
    for (final descriptor in _contextualAccess.keys.toList()) {
      revokeContextualAccess(descriptor);
    }
    return _closing = closeResources([
      for (final release in _releases.keys.toList()) () async => release(),
      for (final retained in _retained.values)
        () async {
          retained.attachment = null;
          retained.owner.dispose();
        },
    ]);
  }
}

enum _ExitCheck { accepted, rejected, prolonged, unavailable, cancelled }

/// One reversible attempt. Only non-human time across the whole check cohort
/// counts; none of these signals crosses into the interpreted plugin API.
final class _ExitPreflight {
  _ExitPreflight(this.threshold);

  final Duration threshold;
  final result = Completer<_ExitCheck>();
  final ended = Completer<void>();
  final finished = Completer<bool>();
  final _cancelled = Completer<bool>();
  final participants = <_RetainedMainContent>{};
  final _elapsed = Stopwatch();
  Timer? _timer;
  bool checking = true;

  void waitForHuman(bool waiting) {
    _timer?.cancel();
    if (!checking) return;
    if (waiting) {
      _elapsed.stop();
    } else {
      _elapsed.start();
      _timer = Timer(
        threshold - _elapsed.elapsed,
        () => finishChecks(_ExitCheck.prolonged),
      );
    }
  }

  void finishChecks(_ExitCheck outcome) {
    if (!checking) return;
    checking = false;
    _timer?.cancel();
    _elapsed.stop();
    ended.complete();
    result.complete(outcome);
  }

  Future<bool> decide(FutureOr<bool> Function() decision) async {
    if (_cancelled.isCompleted) return false;
    final accepted = await Future.any([
      Future<bool>.sync(decision),
      _cancelled.future,
    ]);
    return !_cancelled.isCompleted && accepted;
  }

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete(false);
    finishChecks(_ExitCheck.cancelled);
  }
}

final class _RetainedMainContent {
  _RetainedMainContent({
    required this.owner,
    required this.generation,
    required this.descriptor,
    required this.isActive,
    this.readSetting,
  });
  final RetainedContribution owner;
  final PreparedFrontend generation;
  final PreparedMainContentPresentation descriptor;
  final bool Function() isActive;
  final Object Function(String id)? readSetting;
  _MainContentAttachment? attachment;
}

/// Transient host attachment only, never included in plugin retained records.
final class _MainContentAttachment {
  _MainContentAttachment({
    required this.access,
    required this.context,
    required this.initialize,
  });
  final MainContentAccess access;
  final Map<String, Object?> context;
  final Future<void> Function() initialize;
  Future<void>? _refreshing;
  bool _again = false;

  Future<void> refresh() {
    if (_refreshing case final pending?) {
      _again = true;
      return pending;
    }
    return _refreshing = () async {
      do {
        _again = false;
        await initialize();
      } while (_again && access.isActive);
    }().whenComplete(() => _refreshing = null);
  }
}

void _releaseAll(Iterable<VoidCallback> releases) {
  Object? firstError;
  StackTrace? firstStackTrace;
  for (final release in releases) {
    try {
      release();
    } on Object catch (error, stackTrace) {
      firstError ??= error;
      firstStackTrace ??= stackTrace;
    }
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStackTrace!);
  }
}
