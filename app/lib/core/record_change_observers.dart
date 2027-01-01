part of 'global_settings_service.dart';

typedef _RecordObserver = ({
  int owner,
  String root,
  Map<RecordTypeId, RecordCollectionId> scope,
  void Function() notify,
  void Function()? onOwnerClosed,
});

/// Root-isolate registrations shared only for the lifetime of one worker.
final class _RecordChangeObservers {
  final _listeners = <Object, _RecordObserver>{};

  void Function() add(
    int owner,
    String root,
    Map<RecordTypeId, RecordCollectionId> scope,
    FutureOr<void> Function() onChanged,
    void Function()? onOwnerClosed,
  ) {
    final token = Object();
    _listeners[token] = (
      owner: owner,
      root: root,
      scope: scope,
      notify: _bind(onChanged),
      onOwnerClosed: onOwnerClosed == null ? null : _bind(onOwnerClosed),
    );
    return () => _listeners.remove(token);
  }

  // Run in the subscriber's zone, not the writer's. Catch both synchronous
  // and asynchronous failures without passing private diagnostics to Flutter.
  static void Function() _bind(FutureOr<void> Function() onChanged) =>
      Zone.current.bindCallbackGuarded(() async {
        try {
          await onChanged();
        } on Object {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: FlutterError('A record change observer failed.'),
              library: 'ADELE Settings',
            ),
          );
        }
      });

  void removeOwner(int owner) {
    final callbacks = <void Function()>[];
    _listeners.removeWhere((_, listener) {
      if (listener.owner != owner) return false;
      if (listener.onOwnerClosed case final callback?) callbacks.add(callback);
      return true;
    });
    // Retire the entire owner before any callback can reenter cancellation.
    for (final callback in callbacks) {
      callback();
    }
  }

  void notify(String root, RecordCollectionId collection, RecordTypeId type) {
    // Don't replay to new listeners. Recheck each token because an earlier
    // callback can cancel a subscription or close a whole owner synchronously.
    for (final token in _listeners.keys.toList()) {
      final listener = _listeners[token];
      if (listener != null &&
          listener.root == root &&
          listener.scope[type] == collection) {
        listener.notify();
      }
    }
  }
}
