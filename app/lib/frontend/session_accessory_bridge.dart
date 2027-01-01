import 'dart:async';

import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/widgets.dart';

import 'prepared_frontend.dart';

const _library = 'package:adele_ui/session_accessory_bridge.dart';
const _readId = 'readSessionAccessorySessionId';
const _subscribe = 'subscribeSessionAccessoryRecordChanges';
const _unsubscribe = 'unsubscribeSessionAccessoryRecordChanges';

/// Native capability for one fixed scope. Neither selectors nor a Settings
/// handle cross the presentation boundary.
typedef SessionAccessoryRecordObservation = ({
  bool Function() isCurrent,
  VoidCallback Function(VoidCallback changed, VoidCallback closed) subscribe,
});

/// Compile-only ABI; no Session, backend, or runtime is needed to prepare it.
class SessionAccessoryDeclarations implements EvalPlugin {
  const SessionAccessoryDeclarations();

  @override
  String get identifier => _library;

  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        _library,
        _readId,
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string)),
        ),
      ),
    );
    for (final (name, result) in [
      (_subscribe, CoreTypes.bool),
      (_unsubscribe, CoreTypes.voidType),
    ]) {
      registry.defineBridgeTopLevelFunction(
        BridgeFunctionDeclaration(
          _library,
          name,
          BridgeFunctionDef(
            returns: BridgeTypeAnnotation(BridgeTypeRef(result)),
            params: const [
              BridgeParameter(
                'listener',
                BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.function)),
                false,
              ),
            ],
          ),
        ),
      );
    }
  }

  @override
  void configureForRuntime(Runtime runtime) =>
      throw UnsupportedError('Use a per-presentation SessionAccessoryBridge.');
}

/// Captures the display identity once. Retention leaves only that frozen value,
/// never a native context, callback to the source, or live backend observation.
final class SessionAccessoryBridge extends SessionAccessoryDeclarations
    implements
        PreparedFrontendBridge,
        PreparedFrontendRetainable,
        PreparedFrontendFailureSource {
  SessionAccessoryBridge({
    required String sessionId,
    required VoidCallback validateAccess,
    required VoidCallback onEnd,
    SessionAccessoryRecordObservation? observation,
  }) : _observation = observation,
       _sessionId = $String(sessionId),
       _validateAccess = validateAccess,
       _onEnd = onEnd;

  $String? _sessionId;
  VoidCallback? _validateAccess;
  VoidCallback? _onEnd;
  SessionAccessoryRecordObservation? _observation;
  VoidCallback? _cancel;
  final Map<EvalCallable, VoidCallback> _listeners = Map.identity();
  Map<EvalCallable, VoidCallback>? _pending;

  @override
  VoidCallback? onFailure;

  @override
  void configureForRuntime(Runtime runtime) {
    runtime.registerBridgeFunc(_library, _readId, (_, _, _) {
      try {
        _validateAccess?.call();
        if (_sessionId case final id?) return id;
      } on Object {
        invalidate();
      }
      throw StateError('Session accessory is unavailable.');
    });
    runtime.registerBridgeFunc(_library, _subscribe, (_, _, args) {
      final Object? listener = args.single;
      if (listener is! EvalCallable || !_canObserve) return $bool(false);
      if (_listeners.containsKey(listener)) return $bool(true);
      try {
        _cancel ??= _observation!.subscribe(_changed, _endObservation);
      } on Object {
        _endObservation();
        return $bool(false);
      }
      _listeners[listener] = () => listener.call(runtime, null, const []);
      return $bool(true);
    });
    runtime.registerBridgeFunc(_library, _unsubscribe, (_, _, args) {
      final Object? listener = args.single;
      if (listener is! EvalCallable) return null;
      _pending?.remove(listener);
      if (_listeners.remove(listener) != null && _listeners.isEmpty) {
        _cancel?.call();
        _cancel = null;
      }
      return null;
    });
  }

  bool get _canObserve {
    final source = _observation;
    if (source == null) return false;
    try {
      _validateAccess!();
    } on Object {
      invalidate();
      return false;
    }
    try {
      if (source.isCurrent()) return true;
    } on Object {
      // Loss of Settings alone must not retire the whole presentation.
    }
    _endObservation();
    return false;
  }

  void _changed() {
    if (!_canObserve || _listeners.isEmpty) return;
    // Capture eligibility at each acknowledgement, not at frame time. A new
    // registration (even for the same callback) needs a subsequent event.
    final schedule = _pending == null;
    (_pending ??= Map.identity()).addAll(_listeners);
    if (!schedule) return;
    WidgetsBinding.instance.addPostFrameCallback(_deliver);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _deliver(Duration _) {
    final queued = _pending!;
    _pending = null; // Reentrant changes schedule the next frame.
    for (final entry in queued.entries) {
      if (!_canObserve) return;
      if (!identical(_listeners[entry.key], entry.value)) continue;
      runZonedGuarded(entry.value, (_, _) {
        if (_validateAccess != null) invalidate();
      });
    }
  }

  void _endObservation() {
    _observation = null;
    _listeners.clear();
    _pending?.clear();
    _cancel?.call();
    _cancel = null;
  }

  @override
  void retainPresentation() {
    _validateAccess = null;
    _endObservation();
    final end = _onEnd;
    _onEnd = null;
    end?.call();
  }

  @override
  void invalidate() {
    if (_sessionId == null) return;
    _sessionId = null;
    try {
      retainPresentation();
    } finally {
      // Also fence an interpreted entrypoint that has not returned its widget.
      onFailure?.call();
    }
  }
}
