import 'dart:async';

import 'package:adele_contract/adele_contract.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/async.dart';
import 'package:dart_eval/stdlib/core.dart';

import 'environment_capability_diagnostics.dart';
import 'structured_bridge_data.dart';

/// Structured transport and evaluator settlement for a captured presentation.
/// Route resolution happens only at admission; settlement never resolves again.
final class BackendInvocationBridge {
  BackendInvocationBridge({
    required AdeleRequestChannel? Function(String route) channelFor,
    required void Function() validateAdmission,
    required void Function() validateSettlement,
    required bool Function() isPresentationActive,
    bool redactEvalFailures = false,
    void Function()? validateStream,
    EnvironmentCapabilityDiagnostic? Function(String method)? beginDiagnostic,
  }) : _channelFor = channelFor,
       _validateAdmission = validateAdmission,
       _validateSettlement = validateSettlement,
       _validateStream = validateStream ?? validateSettlement,
       _isPresentationActive = isPresentationActive,
       _redactEvalFailures = redactEvalFailures,
       _beginDiagnostic = beginDiagnostic;

  final AdeleRequestChannel? Function(String route) _channelFor;
  final void Function() _validateAdmission;
  final void Function() _validateSettlement;
  final void Function() _validateStream;
  final bool Function() _isPresentationActive;
  final bool _redactEvalFailures;
  final EnvironmentCapabilityDiagnostic? Function(String method)?
  _beginDiagnostic;
  final Zone _nativeZone = Zone.current;
  final Set<void Function()> _streams = {};
  bool _active = true;

  void _validate(void Function() validate) {
    validate();
    if (!_active) throw StateError('The backend invocation bridge is retired.');
  }

  Future<Object?> request(String route, String method, Object? payload) async {
    final diagnostic = _beginDiagnostic?.call(method);
    var phase = 'admission';
    try {
      _validate(_validateAdmission);
      final channel = _channelFor(route);
      if (channel == null) {
        throw StateError('Backend service is not allowlisted.');
      }
      if (method.isEmpty) {
        throw const FormatException('Backend method is empty.');
      }
      final copied = copyStructuredBridgeData(payload);
      if (copied is! Map<String, Object?>) {
        throw const FormatException('Backend request payload must be a map.');
      }
      phase = 'invocation';
      final result = await channel.request(method, copied);
      phase = 'response';
      _validate(_validateSettlement);
      final response = copyStructuredBridgeData(result);
      diagnostic?.response();
      return response;
    } on Object catch (error) {
      diagnostic?.failure(phase, error);
      rethrow;
    }
  }

  Stream<Object?> stream(String route, String method, Object? payload) {
    late final StreamController<Object?> controller;
    StreamSubscription<Object?>? subscription;
    Future<void>? cancellation;
    var ended = false;
    var quietCleanup = false;
    late final void Function() retire;

    Future<void> cancel() {
      ended = true;
      _streams.remove(retire);
      final current = subscription;
      subscription = null;
      if (current != null) {
        cancellation ??= Future<void>.sync(
          current.cancel,
        ).timeout(const Duration(seconds: 2));
      }
      final pending = cancellation ?? Future<void>.value();
      return quietCleanup ? pending.catchError((Object _) {}) : pending;
    }

    void fail(Object error, StackTrace stack) {
      if (ended) return;
      quietCleanup = true;
      unawaited(cancel().catchError((Object _) {}));
      scheduleMicrotask(() {
        controller.addError(error, stack);
        unawaited(controller.close());
      });
    }

    retire = () {
      if (ended) return;
      quietCleanup = true;
      unawaited(cancel().catchError((Object _) {}));
      scheduleMicrotask(() => unawaited(controller.close()));
    };

    controller = StreamController<Object?>(
      sync: true,
      onListen: () {
        _nativeZone.run(() {
          try {
            _validate(_validateAdmission);
            final channel = _channelFor(route);
            if (channel is! AdeleStreamChannel) {
              throw StateError('Backend stream service is not allowlisted.');
            }
            if (method.isEmpty) {
              throw const FormatException('Backend method is empty.');
            }
            final copied = copyStructuredBridgeData(payload);
            if (copied is! Map<String, Object?>) {
              throw const FormatException(
                'Backend request payload must be a map.',
              );
            }
            _validate(_validateAdmission);
            _streams.add(retire);
            final source = channel.stream(method, copied);
            subscription = source.listen(
              (item) {
                if (ended) return;
                try {
                  _validate(_validateStream);
                  final copied = copyStructuredBridgeData(item);
                  _validate(_validateStream);
                  controller.add(copied);
                } on Object catch (error, stack) {
                  fail(error, stack);
                }
              },
              onError: (Object error, StackTrace stack) {
                if (ended) return;
                try {
                  _validate(_validateStream);
                } on Object catch (failure, trace) {
                  fail(failure, trace);
                  return;
                }
                fail(error, stack);
              },
              onDone: () {
                if (ended) return;
                subscription = null;
                try {
                  _validate(_validateStream);
                  ended = true;
                  _streams.remove(retire);
                  unawaited(controller.close());
                } on Object catch (error, stack) {
                  fail(error, stack);
                }
              },
            );
            if (ended) {
              unawaited(cancel().catchError((Object _) {}));
            } else if (controller.isPaused) {
              subscription!.pause();
            }
          } on Object catch (error, stack) {
            fail(error, stack);
          }
        });
      },
      onPause: () => subscription?.pause(),
      onResume: () {
        try {
          _validate(_validateStream);
          subscription?.resume();
        } on Object catch (error, stack) {
          fail(error, stack);
        }
      },
      onCancel: cancel,
    );
    return controller.stream.map((item) {
      _validate(_validateStream);
      return item;
    });
  }

  $Future<$Value> evalRequest(Runtime runtime, List<$Value?> args) {
    final completion = Completer<$Value>();
    _nativeZone.run(() async {
      try {
        final value = await request(
          args[0]!.$value as String,
          args[1]!.$value as String,
          args[2],
        );
        if (_redactEvalFailures) _validate(_validateSettlement);
        completion.complete(wrapStructuredBridgeData(value));
      } on Object catch (error, stack) {
        // The raw scoped Future is accessible without the settlement helper.
        if (_redactEvalFailures) {
          completion.completeError(
            $String('Backend request unavailable.'),
            StackTrace.empty,
          );
        } else {
          completion.completeError(error, stack);
        }
      }
    });
    completion.future.ignore();
    return $Future<$Value>.wrap(completion.future);
  }

  $Stream evalStream(Runtime runtime, List<$Value?> args) {
    if (_redactEvalFailures && (args[0] is! $String || args[1] is! $String)) {
      return _EvalBackendStream(
        Stream<Object?>.error(
          $String('Backend stream unavailable.'),
          StackTrace.empty,
        ),
        () => _active && _isPresentationActive(),
      );
    }
    final route = args[0]!.$value as String;
    final method = args[1]!.$value as String;
    var events = stream(route, method, args[2]).map(wrapStructuredBridgeData);
    if (_redactEvalFailures) {
      // Sanitize at the stream boundary, not only the supported listen callback:
      // a subscription's asFuture can observe terminal failures directly.
      events = events.handleError((Object _) {
        Error.throwWithStackTrace(
          $String('Backend stream unavailable.'),
          StackTrace.empty,
        );
      });
    }
    return _EvalBackendStream(events, () => _active && _isPresentationActive());
  }

  /// Preserve interpreted success values without exposing native failures.
  static $Future<$Value> settleOperation(
    Runtime runtime,
    List<$Value?> args, {
    EnvironmentCapabilityDiagnostic? diagnostic,
    String? Function(Object error)? matchFailureCode,
    bool Function()? isPresentationActive,
  }) {
    final operation = args.first! as $Future;
    return $Future<$Value>.wrap(
      operation.$value.then<$Value>(
        (value) {
          diagnostic?.settle(null);
          final active = isPresentationActive?.call() ?? true;
          return $List.wrap(
            List<$Value>.unmodifiable([
              $bool(active),
              if (!active)
                const $null()
              else if (value is $Value)
                value
              else
                runtime.wrap(value),
            ]),
          );
        },
        onError: (Object error, StackTrace stack) {
          diagnostic?.settle(error);
          final matched = matchFailureCode?.call(error);
          return $List.wrap(
            List<$Value>.unmodifiable([
              $bool(false),
              matched == null ? const $null() : $String(matched),
            ]),
          );
        },
      ),
    );
  }

  void invalidate() {
    if (!_active) return;
    _active = false;
    retireStreams();
  }

  /// Stop observations without revoking admitted unary requests. Settlement
  /// validation still guards items already buffered by a paused subscription.
  void retireStreams() {
    for (final retire in _streams.toList()) {
      retire();
    }
    _streams.clear();
  }
}

/// The evaluator pin reverses listen's error/done callbacks and passes native
/// exceptions into eval. Keep the correction local to this generic data bridge.
final class _EvalBackendStream extends $Stream {
  _EvalBackendStream(super.value, this.isActive) : super.wrap();

  final bool Function() isActive;

  @override
  $Value? $getProperty(Runtime runtime, String identifier) {
    if (identifier == 'map') {
      return $Function((runtime, _, args) {
        final convert = args[0] as EvalCallable;
        return _EvalBackendStream(
          $value.map((event) {
            if (!isActive()) return const $null();
            try {
              return convert.call(runtime, null, [runtime.wrap(event)]);
            } on Object {
              throw $String('Invalid backend stream item.');
            }
          }),
          isActive,
        );
      });
    }
    if (identifier == 'listen') {
      return $Function((runtime, _, args) {
        final onData = args[0] is $null ? null : args[0] as EvalCallable?;
        var onError = args[1] is $null ? null : args[1] as EvalCallable?;
        var onDone = args[2] is $null ? null : args[2] as EvalCallable?;
        final cancelOnError = args[3]?.$value == true;
        StreamSubscription<dynamic>? subscription;
        var ended = false;
        bool call(EvalCallable? callback, List<$Value?> values) {
          if (!isActive()) return false;
          try {
            callback?.call(runtime, null, values);
            return true;
          } on Object {
            // An observer cannot fail its producer or the enclosing presentation.
            return false;
          }
        }

        void done() {
          if (ended) return;
          ended = true;
          call(onDone, []);
        }

        void fail(Object error) {
          if (ended) return;
          unawaited(subscription?.cancel().catchError((Object _) {}));
          call(onError, [
            error is $String ? error : $String('Backend stream unavailable.'),
          ]);
          if (cancelOnError) {
            ended = true;
          } else {
            done();
          }
        }

        subscription = $value.listen(
          (event) {
            if (!ended && !call(onData, [runtime.wrap(event)])) {
              fail($String('Backend stream observer failed.'));
            }
          },
          onError: fail,
          onDone: done,
        );
        return _EvalBackendSubscription(
          subscription,
          onCancel: () {
            ended = true;
          },
          onError: (callback) {
            onError = callback;
          },
          onDone: (callback) {
            onDone = callback;
          },
        );
      });
    }
    return super.$getProperty(runtime, identifier);
  }
}

final class _EvalBackendSubscription extends $StreamSubscription {
  _EvalBackendSubscription(
    super.value, {
    required this.onCancel,
    required this.onError,
    required this.onDone,
  }) : super.wrap();

  final void Function() onCancel;
  final void Function(EvalCallable?) onError;
  final void Function(EvalCallable?) onDone;

  @override
  $Value? $getProperty(Runtime runtime, String identifier) {
    if (identifier == 'pause') {
      return $Function((_, _, args) {
        // The pin's dynamic invocation leaves an omitted optional argument in
        // the argument slot. Only an actual Future is a resume signal.
        final signal = args.isNotEmpty ? args[0]?.$value : null;
        $value.pause(signal is Future<void> ? signal : null);
        return const $null();
      });
    }
    if (identifier == 'cancel') {
      return $Function((_, _, _) {
        onCancel();
        // Observation revocation is immediate; bounded producer cleanup failure
        // must not leak a native diagnostic into the evaluator.
        return $Future.wrap(
          $value.cancel().then<$Value>(
            (_) => const $null(),
            onError: (Object _) => const $null(),
          ),
        );
      });
    }
    if (identifier == 'onError' || identifier == 'onDone') {
      return $Function((_, _, args) {
        final callback = args[0] is $null ? null : args[0] as EvalCallable?;
        (identifier == 'onError' ? onError : onDone)(callback);
        return const $null();
      });
    }
    return super.$getProperty(runtime, identifier);
  }
}
