import 'dart:async';

import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/widgets.dart';

import 'session_accessory_host.dart';

/// Safe attachment failure; no storage or plugin diagnostic crosses into UI.
final class RememberedVisibilityUnavailable implements Exception {
  const RememberedVisibilityUnavailable();
}

/// Current-Session ownership. The widget host reconciles before rendering, so
/// registry notification cannot detach views during exit retention.
final class MainContentController extends ChangeNotifier {
  MainContentController({
    required this.session,
    required this.extensions,
    this.isCurrent,
  }) {
    _changes = extensions.changes.listen((_) => _notify());
  }

  final Session session;
  final ExtensionRegistry extensions;
  final bool Function()? isCurrent;
  late final StreamSubscription<void> _changes;
  final List<_MainContentAccess> _groups = [];
  final _accessoryMounts = SessionAccessoryMounts();
  bool _closed = false;
  bool _retaining = false;
  bool _reconciling = false;
  bool _contextEnded = false;

  bool get _hasContext {
    if (_contextEnded) return false;
    try {
      if (isCurrent?.call() ?? true) return true;
    } on Object {
      // A failed context check cannot retain authority.
    }
    _contextEnded = true;
    return false;
  }

  void Function(MainContentEntry entry, bool keyboardFocus)? onFocus;

  bool get hasSession => !_closed && !_retaining && _hasContext;

  bool get visibilityUnavailable =>
      _groups.any((group) => group._visibilityUnavailable);

  MainContentAccess? attached(
    ExtensionBinding<MainContentContribution> owner,
  ) => hasSession
      ? _groups
            .where(
              (group) =>
                  group.binding.isSameRegistration(owner) &&
                  group._attached &&
                  group.isActive,
            )
            .firstOrNull
      : null;

  bool owns(MainContentAccess access) =>
      hasSession && _groups.contains(access) && access.isActive;

  /// Finds only an already attached exact registration and action object.
  /// This is an admission check, never discovery or contribution initialization.
  MainContentActionEntry? findAction(
    ExtensionBinding<MainContentContribution> owner,
    MainContentAction action,
  ) {
    if (!hasSession) return null;
    for (final group in _groups) {
      if (!group.binding.isSameRegistration(owner)) continue;
      for (final entry in group.actions) {
        if (identical(entry._action, action) && entry.isActive) return entry;
      }
      return null;
    }
    return null;
  }

  /// Each exact registration owns one contiguous group in declared order.
  List<MainContentEntry> get entries {
    if (_closed) return const [];
    return List.unmodifiable(_orderedGroups.expand((group) => group._entries));
  }

  /// Input actions are independent of whether their contribution has any panes.
  List<MainContentActionEntry> get actions {
    if (_closed) return const [];
    return List.unmodifiable(
      _orderedGroups
          .where((group) => group.isActive)
          .expand((group) => group.actions),
    );
  }

  List<_MainContentAccess> get _orderedGroups {
    final groups = _groups.toList()
      ..sort((a, b) {
        final order = a.order.compareTo(b.order);
        return order != 0
            ? order
            : a.binding.id.value.compareTo(b.binding.id.value);
      });
    return groups;
  }

  void reconcile() {
    if (_closed || _retaining || _reconciling) return;
    if (!_hasContext) {
      for (final group in _groups) {
        group._retire();
      }
      return;
    }
    _reconciling = true;
    try {
      final bindings = extensions.discover(mainContentContributions);
      for (final group in _groups.toList()) {
        if (!bindings.any(group.binding.isSameRegistration)) {
          _groups.remove(group);
          group._retire();
        }
      }
      for (final binding in bindings) {
        if (_closed || _retaining) break;
        if (_groups.any((group) => group.binding.isSameRegistration(binding))) {
          continue;
        }
        final MainContentContribution contribution;
        try {
          contribution = binding.value;
        } on StaleExtensionBinding {
          continue;
        }
        final group = _MainContentAccess(this, binding, contribution);
        _groups.add(group);
        unawaited(
          Future<void>.sync(() {
            group._validate();
            final attachment = contribution.attach(group);
            if (attachment is Future<void>) {
              return attachment.then<void>((_) {
                group._attached = true;
                _notify();
              });
            }
            group._attached = true;
          }).then<void>(
            (_) {},
            onError: (Object error, StackTrace stack) {
              // Keep the failed registration recorded: unrelated rebuilds do not
              // retry an attachment. Failure is local to this collection.
              group._visibilityUnavailable =
                  error is RememberedVisibilityUnavailable;
              if (_retaining) {
                group._retired = true;
              } else {
                group._retire();
              }
              _notify();
            },
          ),
        );
      }
    } finally {
      _reconciling = false;
    }
  }

  /// One-way shutdown retention preserves views, never executable authority.
  /// Resources are released when the retained host is disposed.
  void retainForShutdown() => _retaining = true;

  void _notify() {
    if (!_closed && !_retaining && !_reconciling) notifyListeners();
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    onFocus = null;
    unawaited(_changes.cancel());
    for (final group in _groups) {
      group._retire();
    }
    _groups.clear();
    super.dispose();
  }
}

/// An action captured from one exact contribution and Session attachment.
final class MainContentActionEntry {
  MainContentActionEntry._(this._owner, this._action);

  final _MainContentAccess _owner;
  final MainContentAction _action;

  String get id => _action.id;
  String get label => _action.label;
  bool get isActive => _owner._attached && _owner.isActive;

  /// Unlike pane content, each explicit opening receives a fresh presentation.
  Widget createPresentation() {
    if (!isActive) throw StateError('Main Content action is unavailable.');
    final presentation = _action.createPresentation(_owner);
    if (!isActive) throw StateError('Main Content action is unavailable.');
    return presentation;
  }
}

/// Stable app-private row identity and presentation/resource lifetime.
final class MainContentEntry {
  MainContentEntry._(this._controller, this._owner, MainContentPane pane)
    : _pane = pane,
      _info = MainContentPaneInfo(
        id: pane.id,
        title: pane.title,
        canClose: pane.onClose != null,
      );

  final MainContentController _controller;
  final _MainContentAccess _owner;
  final MainContentPane _pane;
  MainContentPaneInfo _info;
  Widget? _presentation;
  bool _removed = false;

  MainContentPaneInfo get info => _info;
  bool get isActive =>
      !_removed &&
      !_controller._closed &&
      !_controller._retaining &&
      _controller._hasContext &&
      _owner.isActive;

  Widget get presentation {
    if (_presentation case final retained?) return retained;
    try {
      if (!isActive) throw StateError('Main Content pane is retired.');
      final created = _pane.createPresentation();
      if (!isActive) throw StateError('Main Content pane is retired.');
      return _presentation = SessionAccessoryPaneScope(
        mounts: _controller._accessoryMounts,
        extensions: _controller.extensions,
        owner: _owner,
        isActive: () => isActive,
        child: created,
      );
    } on Object {
      return _presentation = const Center(
        child: Text('Main Content presentation is unavailable.'),
      );
    }
  }

  void requestClose() {
    if (!isActive) return;
    try {
      _pane.onClose?.call();
    } on Object {
      // Owner failure does not close the pane or affect its siblings.
    }
  }

  void requestKeyboardFocus(VoidCallback ordinaryFocus) {
    if (!isActive) return;
    try {
      (_pane.requestFocus ?? ordinaryFocus)();
    } on Object {
      // Native focus failure must not affect other mounted panes.
    }
  }

  void _remove() {
    if (_removed) return;
    _removed = true;
    try {
      _pane.release?.call();
    } on Object {
      // Removal is final even if cleanup fails; other owners still release.
    }
  }
}

final class _MainContentAccess implements MainContentAccess {
  _MainContentAccess(
    this.controller,
    this.binding,
    MainContentContribution contribution,
  ) : order = contribution.order,
      _detach = contribution.detach {
    actions = List.unmodifiable([
      for (final action in contribution.actions)
        MainContentActionEntry._(this, action),
    ]);
  }

  final MainContentController controller;
  final ExtensionBinding<MainContentContribution> binding;
  final int order;
  final void Function(MainContentAccess)? _detach;
  late final List<MainContentActionEntry> actions;
  final List<MainContentEntry> _entries = [];
  bool _attached = false;
  bool _visibilityUnavailable = false;
  bool _retired = false;
  bool _detached = false;

  @override
  bool get isActive {
    if (_retired ||
        controller._closed ||
        controller._retaining ||
        !controller._hasContext) {
      return false;
    }
    try {
      binding.validate();
      return true;
    } on StaleExtensionBinding {
      return false;
    }
  }

  void _validate() {
    if (!isActive) throw StateError('Main Content access is retired.');
  }

  @override
  Session get session {
    _validate();
    return controller.session;
  }

  @override
  List<MainContentPaneInfo> get panes {
    _validate();
    return List.unmodifiable(_entries.map((entry) => entry.info));
  }

  @override
  Widget buildSessionAccessoryLocation(
    SessionAccessoryLocation location, {
    bool Function()? isPresentationActive,
  }) {
    _validate();
    return SessionAccessoryPlacement(
      owner: this,
      location: location,
      isPresentationActive: isPresentationActive,
    );
  }

  @override
  void open(MainContentPane pane) {
    _validate();
    if (_entries.any((entry) => entry.info.id == pane.id)) {
      throw ArgumentError.value(pane.id, 'id', 'Duplicate Main Content pane.');
    }
    _entries.add(MainContentEntry._(controller, this, pane));
    controller._notify();
  }

  MainContentEntry _entry(String id) {
    _validate();
    for (final entry in _entries) {
      if (entry.info.id == id) return entry;
    }
    throw ArgumentError.value(id, 'id', 'Unknown Main Content pane.');
  }

  @override
  void setTitle(String id, String title) {
    final entry = _entry(id);
    entry._info = MainContentPaneInfo(
      id: id,
      title: title,
      canClose: entry.info.canClose,
    );
    controller._notify();
  }

  @override
  void setOrder(List<String> ids) {
    _validate();
    final byId = {for (final entry in _entries) entry.info.id: entry};
    if (ids.length != byId.length ||
        ids.toSet().length != ids.length ||
        ids.any((id) => !byId.containsKey(id))) {
      throw ArgumentError('Main Content order must be a complete permutation.');
    }
    final ordered = [for (final id in ids) byId[id]!];
    _entries
      ..clear()
      ..addAll(ordered);
    controller._notify();
  }

  @override
  void remove(String id) {
    _validate();
    final index = _entries.indexWhere((entry) => entry.info.id == id);
    if (index < 0) return;
    _entries.removeAt(index)._remove();
    controller._notify();
  }

  @override
  void focus(String id, {bool keyboardFocus = false}) {
    final entry = _entry(id);
    controller.onFocus?.call(entry, keyboardFocus);
  }

  void _retire() {
    if (_detached) return;
    _retired = true;
    _detached = true;
    final removed = _entries.toList();
    _entries.clear();
    for (final entry in removed) {
      entry._remove();
    }
    try {
      _detach?.call(this);
    } on Object {
      // Failure to discard attachment state cannot retain access or other owners.
    }
  }
}
