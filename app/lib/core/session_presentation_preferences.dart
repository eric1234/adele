part of 'product_lifecycle.dart';

/// Remembered presentation state for a captured Session. SQLite owns the value;
/// only live change subscriptions are retained here.
final class SessionPresentationPreferences {
  SessionPresentationPreferences._(this._lifecycle);

  final ProductLifecycleCoordinator _lifecycle;
  final _observers =
      <(SessionId, PresentationPreferenceKey), Map<Object, void Function()>>{};

  ProjectDatabase _database(Session session) {
    _lifecycle.validateSessionInput(session);
    return _lifecycle.databaseForSession(
      session.id,
      accessMode: ProjectStorageAccessMode.durableOrTemporary,
    )!;
  }

  bool? readBool(Session session, PresentationPreferenceKey key) =>
      _database(session).readBooleanPreference(session.id, key);

  void writeBool(Session session, PresentationPreferenceKey key, bool value) {
    final changed = _database(
      session,
    ).writeBooleanPreference(session.id, key, value);
    if (!changed) return;
    final address = (session.id, key);
    final tokens = _observers[address]?.keys.toList();
    if (tokens == null) return;
    for (final token in tokens) {
      // A previous listener may have detached this one or closed the lifecycle.
      _observers[address]?[token]?.call();
    }
  }

  void _close() => _observers.clear();

  /// Signals a committed change. Read the current value explicitly, including
  /// on initial attachment. Neither registration nor detachment accesses SQLite.
  void Function() observe(
    Session session,
    PresentationPreferenceKey key,
    void Function() listener,
  ) {
    _lifecycle.validateSessionInput(session);
    final address = (session.id, key);
    final token = Object();
    (_observers[address] ??= {})[token] = Zone.current.bindCallbackGuarded(
      listener,
    );
    return () {
      final listeners = _observers[address];
      listeners?.remove(token);
      if (listeners != null && listeners.isEmpty) _observers.remove(address);
    };
  }
}
