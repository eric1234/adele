part of 'prepared_main_content_host.dart';

/// App-private authority for exactly one contribution's attached singleton.
/// The pane identity, not the shared remembered value, is live visibility.
final class RememberedMainContentVisibility {
  RememberedMainContentVisibility._(
    this._host,
    this._access,
    this._session,
    this._live,
    this._open,
    this._remove,
    this._write,
  );

  final PreparedMainContentHost _host;
  final MainContentAccess _access;
  final Session _session;
  final bool Function() _live;
  final Object Function() _open;
  final VoidCallback _remove;
  final void Function(bool) _write;
  final _pending = ValueNotifier(false);
  Future<void>? _preparing;
  Object? _pane;

  bool get visible => _pane != null;
  bool get _admitted =>
      _live() &&
      identical(_host._singletons[_access], this) &&
      _host._accepting &&
      !_host._preflighting &&
      !_host._departing.contains(_session) &&
      _host.actionCoordinator.canInteract(_access);
  bool get canChange => !_pending.value && _admitted;

  Widget _gateInput(Widget child) => ValueListenableBuilder<bool>(
    valueListenable: _pending,
    child: child,
    builder: (_, pending, content) => IgnorePointer(
      ignoring: pending,
      child: ExcludeFocus(excluding: pending, child: content!),
    ),
  );

  Future<void> setVisible(bool requested) => _setVisible(requested);

  Future<void> _toggle(bool Function() commandActive) =>
      _setVisible(!visible, commandActive: commandActive);

  Future<void> _setVisible(
    bool requested, {
    bool Function()? commandActive,
  }) async {
    if (!canChange || !(commandActive?.call() ?? true)) {
      throw StateError('Singleton visibility is unavailable.');
    }
    if (requested == visible) return;
    final pane = _pane;
    final lifecycle = _host._lifecycles[pane]?.$3;
    final revision = _host._exitRevision;
    void validate() {
      if (!_admitted ||
          !(commandActive?.call() ?? true) ||
          revision != _host._exitRevision ||
          !identical(pane, _pane) ||
          !identical(lifecycle, _host._lifecycles[pane]?.$3)) {
        throw StateError('Singleton visibility attachment changed.');
      }
    }

    _pending.value = true;
    _host.actionCoordinator.invalidateAvailability();
    try {
      if (lifecycle != null) {
        _preparing = lifecycle.prepareToDeactivate();
        await _preparing;
      }
      validate();
      _write(requested);
      // Synchronous committed-change observers may have retired this capture.
      validate();
      if (requested) {
        _pane = _open();
      } else {
        _remove();
        _pane = null;
      }
    } finally {
      _preparing = null;
      _pending.value = false;
      _host.actionCoordinator.invalidateAvailability();
    }
  }
}
