import 'dart:async';

import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';

/// Gate observations without fencing the actual owner's local binding. Only a
/// fresh protected read can observe the external writer's committed rotation.
final class SiwcConsumerStore implements SiwcStore {
  SiwcConsumerStore(SiwcSession session)
    : _store = SiwcMemoryStore(_active(session));

  final SiwcStore _store;
  SiwcReadGate? _next;
  Completer<void>? _nextCheck;
  int reads = 0;

  static SiwcProtectedState _active(SiwcSession s) => SiwcProtectedState(
    hostId: s.registration.hostId,
    status: SiwcStatus.active,
    registration: s.registration,
    session: s,
    lifecycle: '0123456789abcdef0123456789abcdef',
  );

  SiwcReadGate gateNextRead() => _next = SiwcReadGate();
  Future<void> nextLocalCheck() => (_nextCheck = Completer<void>()).future;

  Future<void> replace(SiwcSession replacement) async {
    final observation = await _store.observe();
    try {
      final lease = await observation.reserve();
      await lease.commit(_active(replacement));
    } finally {
      await observation.release();
    }
  }

  @override
  String get hostId => _store.hostId;

  @override
  Future<SiwcObservation> observe({bool reconcile = false}) async {
    reads++;
    final next = _next;
    _next = null;
    if (next != null) {
      next.entered.complete();
      await next.release.future;
    }
    return _store.observe(reconcile: reconcile);
  }

  @override
  void checkLive() {
    _store.checkLive();
    _nextCheck?.complete();
    _nextCheck = null;
  }

  @override
  Future<void> close() => _store.close();
}

final class SiwcReadGate {
  final entered = Completer<void>(), release = Completer<void>();
}
