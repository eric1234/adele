import 'dart:async';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_settings/adele_settings.dart';

import 'backend_connection.dart';
import 'prepared_plugin_catalog.dart';

/// A presentation-local channel to one captured backend and context.
/// Neither plugin identity nor configuration selection crosses this boundary.
final class OwningBackendChannel {
  OwningBackendChannel({
    required PluginBackendConnection connection,
    required ConfigurationContextId configurationContext,
    required Iterable<String> backendServices,
    required void Function() validateOwner,
    required void Function() validatePresentation,
    void Function() Function(void Function())? observeOwnerRetirement,
  }) : this._(
         connection,
         configurationContext,
         backendServices,
         validateOwner,
         validatePresentation,
         observeOwnerRetirement,
         null,
       );

  /// A saved slot gets one dedicated service on the exact backend's default
  /// context. Its methods and record selector cannot be widened by a caller.
  OwningBackendChannel.credentialPresentation({
    required PluginBackendConnection connection,
    required PreparedSettingsCredentialPresentation descriptor,
    required ConfigurationRecordId recordId,
    required void Function() validateOwner,
    required void Function() validatePresentation,
    required void Function() Function(void Function()) observeOwnerRetirement,
  }) : this._(
         connection,
         connection.defaultConfigurationContext,
         [descriptor.service],
         validateOwner,
         validatePresentation,
         observeOwnerRetirement,
         (descriptor, recordId),
       );

  OwningBackendChannel._(
    this._connection,
    ConfigurationContextId configurationContext,
    Iterable<String> backendServices,
    this._validateOwner,
    this._validatePresentation,
    this._observeOwnerRetirement,
    this._credentialScope,
  ) {
    for (final serviceId in backendServices) {
      adeleValidateServiceId(serviceId);
      if (_channels.containsKey(serviceId)) {
        throw const FormatException(
          'backendServices must not contain duplicates.',
        );
      }
      _channels[serviceId] = _connection.channelFor(
        configurationContext,
        serviceId,
      );
    }
    // Validate context ownership even when there are no allowlisted services.
    _connection.validateConfigurationContext(configurationContext);
    validate();
  }

  final PluginBackendConnection _connection;
  final void Function() _validateOwner;
  final void Function() _validatePresentation;
  final void Function() Function(void Function())? _observeOwnerRetirement;
  final (PreparedSettingsCredentialPresentation, ConfigurationRecordId)?
  _credentialScope;
  final Map<String, AdeleRequestChannel> _channels = {};

  bool get isCredentialPresentation => _credentialScope != null;

  Map<String, Object?> _snapshotRequest(
    String method,
    Map<String, Object?> payload, {
    required bool streaming,
  }) {
    final scope = _credentialScope;
    if (scope != null) {
      final descriptor = scope.$1;
      final allowed = streaming ? descriptor.stream : descriptor.unary;
      if (!allowed.any((name) => method == '${descriptor.service}.$name')) {
        throw StateError('Backend operation is not allowlisted.');
      }
    }
    final snapshot = adeleSnapshotJsonMap(
      payload,
      maxNodes: adelePluginBackendJsonMaxNodes,
    );
    if (scope != null) {
      // Inspect only the immutable selector that will actually be sent. Other
      // arguments belong to the owning service's strict operation contract.
      final record = snapshot['record'];
      if (record is! Map<String, Object?> ||
          record.length != 1 ||
          record['recordId'] != scope.$2.value) {
        throw const FormatException('Invalid saved record selector.');
      }
    }
    return snapshot;
  }

  void validate() {
    _validatePresentation();
    _validateOwner();
    if (_connection.isClosed) {
      throw const PluginConnectionClosed('The owning backend is closed.');
    }
  }

  Future<Object?> request(
    String serviceId,
    String method,
    Map<String, Object?> payload,
  ) async {
    validate();
    final channel = _channels[serviceId];
    if (channel == null) {
      throw StateError('Backend service is not allowlisted.');
    }
    final snapshot = _snapshotRequest(method, payload, streaming: false);
    validate();
    final Object? result;
    try {
      result = await channel.request(method, snapshot);
    } finally {
      validate();
    }
    return adeleSnapshotJsonMap({
      'value': result,
    }, maxNodes: adelePluginBackendJsonMaxNodes)['value'];
  }

  /// Opens only on listen. Pausing and cancellation reach the captured transport;
  /// retirement fences delivery before waiting for producer cleanup.
  Stream<Object?> stream(
    String serviceId,
    String method,
    Map<String, Object?> payload,
  ) {
    late final StreamController<Object?> controller;
    StreamSubscription<Object?>? subscription;
    void Function()? detach;
    var ended = false;
    var failed = false;
    Future<void>? cancellation;

    void finish() {
      ended = true;
      detach?.call();
      detach = null;
    }

    Future<void> cancel() {
      finish();
      final current = subscription;
      subscription = null;
      if (current != null) {
        cancellation ??= Future<void>.sync(
          current.cancel,
        ).timeout(const Duration(seconds: 2));
      }
      final pending = cancellation ?? Future<void>.value();
      return failed ? pending.catchError((Object _) {}) : pending;
    }

    void fail(Object error, StackTrace stack) {
      if (ended) return;
      failed = true;
      unawaited(cancel().catchError((Object _) {}));
      // Retirement may run from the consumer's onData callback. Revoke now,
      // but defer terminal delivery until the synchronous item has unwound.
      scheduleMicrotask(() {
        controller.addError(error, stack);
        unawaited(controller.close());
      });
    }

    controller = StreamController<Object?>(
      sync: true,
      onListen: () {
        try {
          validate();
          final channel = _channels[serviceId];
          if (channel is! AdeleStreamChannel) {
            throw StateError('Backend stream service is not allowlisted.');
          }
          final snapshot = _snapshotRequest(method, payload, streaming: true);
          detach = _observeOwnerRetirement?.call(() {
            fail(
              const PluginConnectionClosed('The owning backend is retired.'),
              StackTrace.current,
            );
          });
          validate();
          if (ended) return;
          subscription = channel
              .stream(method, snapshot)
              .listen(
                (item) {
                  if (ended) return;
                  try {
                    validate();
                    final value = adeleSnapshotJsonMap({
                      'value': item,
                    }, maxNodes: adelePluginBackendJsonMaxNodes)['value'];
                    validate();
                    controller.add(value);
                  } on Object catch (error, stack) {
                    fail(error, stack);
                  }
                },
                onError: (Object error, StackTrace stack) {
                  try {
                    validate();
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
                    validate();
                    finish();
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
      },
      onPause: () => subscription?.pause(),
      onResume: () {
        try {
          validate();
          subscription?.resume();
        } on Object catch (error, stack) {
          fail(error, stack);
        }
      },
      onCancel: cancel,
    );
    // Revalidate at delivery too: a consumer may have paused with an already
    // admitted item buffered before retirement.
    return controller.stream.map((item) {
      validate();
      return item;
    });
  }
}
