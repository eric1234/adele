import 'dart:async';

import 'package:adele_contract/adele_contract.dart';

import 'adele_backend_records.dart';
import 'adele_plugin_backend_support.dart' show AdeleHostRequestMultiplexer;
import 'src/backend_record_identity.dart';

part 'src/managed_credentials.dart';

/// The explicitly granted, generation-scoped credential infrastructure service.
const backendCredentialServiceId = 'adele.credentials';

/// Bounded credential outcomes, without native errors, references or secrets.
enum AdeleCredentialFailureKind {
  notAuthorized,
  notConfigured,
  missingLocally,
  storageUnavailable,
  invalidCredentialBinding,
  reconciliationRequired,
  staleConfiguration,
  generationUnavailable,
  credentialAccessFailed,
  captureCapacity,
}

final class AdeleCredentialFailure implements Exception {
  const AdeleCredentialFailure(this.kind);

  final AdeleCredentialFailureKind kind;

  @override
  String toString() => 'Credential access failed (${kind.name}).';
}

/// Access to declared record slots through one generation's host grant.
///
/// Binding does not grant authority. The host checks the exact installation,
/// record binding and generation; neither a record ID nor this client is a
/// credential reference. Managed access requires an explicit live capture.
final class AdeleCredentialClient {
  AdeleCredentialClient({
    required AdeleHostRequestMultiplexer hostRequests,
    required String hostInfrastructureContext,
  }) : _hostRequests = hostRequests,
       _context = hostInfrastructureContext,
       _channel = hostRequests.bindInfrastructure(
         hostInfrastructureContext: hostInfrastructureContext,
         serviceId: backendCredentialServiceId,
       );

  final AdeleRequestChannel _channel;
  final AdeleHostRequestMultiplexer _hostRequests;
  final String _context;
  static final _startupClaimed = Expando<bool>();

  /// Takes this generation's optional, already-issued managed capture. No host
  /// request is made. Share the returned capture, then release it once the
  /// receive loop can process the acknowledgement. Ordinary records alone do
  /// not supply a capture. Malformed or duplicate handoffs fail closed.
  AdeleCredentialCapture? takeStartupManagedCapture(Object? bootstrap) {
    if (bootstrap is! Map) {
      throw const FormatException('Invalid backend bootstrap.');
    }
    if (!bootstrap.containsKey('startupManagedCapture')) return null;
    if (bootstrap['hostInfrastructureContext'] != _context) {
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.notAuthorized,
      );
    }
    final supplied = bootstrap['startupManagedCapture'];
    if (supplied is! Map) {
      throw const FormatException('Invalid credential capture.');
    }
    // A second client over this multiplexer or the same bootstrap payload must
    // not create an independent release fence or managed-operation budget.
    if (_startupClaimed[_hostRequests] == true ||
        _startupClaimed[supplied] == true) {
      throw StateError('Startup managed capture already taken.');
    }
    final capture = _decodeCapture(supplied);
    _startupClaimed[_hostRequests] = _startupClaimed[supplied] = true;
    return capture;
  }

  /// Captures current nonsecret records and their host-owned credential scope.
  /// This does not change startup reads or any previously returned capture.
  Future<AdeleCredentialCapture> captureCurrentConfiguration() async {
    final response = await _credentialRequest(
      _channel,
      'captureCurrentConfiguration',
      <String, Object?>{},
    );
    try {
      return _decodeCapture(response);
    } on FormatException {
      throw _credentialFailure(response);
    }
  }

  AdeleCredentialCapture _decodeCapture(Object? response) {
    final data = adeleCopyCredentialCapture(response);
    return AdeleCredentialCapture._(
      _channel,
      data['capture']! as String,
      data['records']! as List<Map<String, Object>>,
      data['isComplete']! as bool,
    );
  }

  /// Returns a nonempty, NUL-free secret of at most 2560 strict UTF-8 bytes.
  /// No failure retains a response payload or underlying exception.
  Future<String> readCredential({
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
  }) async {
    Object? response;
    try {
      // A fresh plain map crosses AOT isolate groups; unmodifiable wrappers do not.
      response = await _channel.request('readCredential', {
        'collection': collection,
        'recordType': recordType,
        'recordId': recordId,
        'slot': slot,
      });
    } on AdeleRemoteFailure catch (failure) {
      throw AdeleCredentialFailure(switch (failure.code) {
        'host_infrastructure_unavailable' || 'host_invocation_unavailable' =>
          AdeleCredentialFailureKind.generationUnavailable,
        'service_unavailable' => AdeleCredentialFailureKind.notAuthorized,
        _ => AdeleCredentialFailureKind.credentialAccessFailed,
      });
    } on Object {
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.credentialAccessFailed,
      );
    }

    // The multiplexer snapshots responses synchronously before completing calls.
    if (response is Map<String, Object?> && response.length == 1) {
      final secret = response['secret'];
      if (secret is String && _validSecret(secret)) return secret;
      final failure = response['failure'];
      for (final kind in AdeleCredentialFailureKind.values) {
        if (failure == kind.name) throw AdeleCredentialFailure(kind);
      }
    }
    throw const AdeleCredentialFailure(
      AdeleCredentialFailureKind.credentialAccessFailed,
    );
  }
}

/// Immutable nonsecret records with one independently releasable credential scope.
///
/// The host owns authority and freshness. Retaining this object cannot extend its
/// generation or follow later configuration changes. Release it when no longer used.
final class AdeleCredentialCapture {
  AdeleCredentialCapture._(
    this._channel,
    this._capture,
    this.records,
    this.isComplete,
  );

  final AdeleRequestChannel _channel;
  final String _capture;

  /// Deeply copied records using the bounded [AdeleBackendRecords] grammar.
  final List<Map<String, Object>> records;

  /// False when invalid records were omitted, including an all-invalid result.
  final bool isComplete;

  bool _released = false;
  Future<void>? _releasing;
  int _managedInFlight = 0;

  /// Selects a managed slot within this capture, without reading or authorizing
  /// it. The host checks the actual capture and `managesCredentialSlots` grant.
  AdeleManagedCredential managedCredential({
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
  }) {
    if (_released) throw _managedStaleCapture;
    if (!adeleValidManagedCredentialSelector(
      collection: collection,
      recordType: recordType,
      recordId: recordId,
      slot: slot,
    )) {
      throw const AdeleManagedCredentialFailure(
        AdeleManagedCredentialFailureKind.notAuthorized,
      );
    }
    return AdeleManagedCredential._(
      this,
      collection,
      recordType,
      recordId,
      slot,
    );
  }

  /// Reads one declared slot from this capture, never the startup scope.
  /// No failure retains a response payload or underlying exception.
  Future<String> readCredential({
    required String collection,
    required String recordType,
    required String recordId,
    required String slot,
  }) async {
    _validate();
    Object? response;
    try {
      response = await _credentialRequest(_channel, 'readCapturedCredential', {
        'capture': _capture,
        'collection': collection,
        'recordType': recordType,
        'recordId': recordId,
        'slot': slot,
      });
    } finally {
      // Revocation also fences reads admitted before release, even on late success.
      _validate();
    }
    if (response is Map<String, Object?> && response.length == 1) {
      final secret = response['secret'];
      if (secret is String && _validSecret(secret)) return secret;
    }
    throw _credentialFailure(response);
  }

  /// Synchronously revokes local access and late publication, then releases host
  /// bookkeeping. Repeated calls return the same future, including on failure.
  /// Already delivered secrets cannot be revoked or erased by this operation.
  Future<void> release() {
    _released = true;
    if (_releasing != null) return _releasing!;
    final releasing = Completer<void>();
    _releasing = releasing.future;
    releasing.complete(_release());
    return releasing.future;
  }

  Future<void> _release() async {
    final response = await _credentialRequest(_channel, 'releaseCapture', {
      'capture': _capture,
    });
    if (response is Map<String, Object?> &&
        response.length == 1 &&
        response['released'] == true) {
      return;
    }
    throw _credentialFailure(response);
  }

  void _validate() {
    if (_released) {
      throw const AdeleCredentialFailure(
        AdeleCredentialFailureKind.staleConfiguration,
      );
    }
  }
}

final _captureHandle = RegExp(r'^[0-9a-f]{32}-[0-9a-f]{16}$');

/// Validates and snapshots only the capture's bounded transport representation.
/// Neither a structural copy nor an opaque handle grants authority.
Map<String, Object> adeleCopyCredentialCapture(Object? value) {
  if (value is Map && value.length == 3) {
    final handle = value['capture'];
    final complete = value['isComplete'];
    if (handle is String &&
        handle.length == 49 &&
        _captureHandle.firstMatch(handle)?.end == handle.length &&
        handle.substring(33) != '0000000000000000' &&
        complete is bool) {
      return Map.unmodifiable(<String, Object>{
        'capture': handle,
        'records': adeleCopyBackendRecords(value['records']),
        'isComplete': complete,
      });
    }
  }
  throw const FormatException('Invalid credential capture.');
}

Future<Object?> _credentialRequest(
  AdeleRequestChannel channel,
  String method,
  Map<String, Object?> payload,
) async {
  try {
    return await channel.request(method, payload);
  } on AdeleRemoteFailure catch (failure) {
    throw AdeleCredentialFailure(switch (failure.code) {
      'host_infrastructure_unavailable' || 'host_invocation_unavailable' =>
        AdeleCredentialFailureKind.generationUnavailable,
      'service_unavailable' => AdeleCredentialFailureKind.notAuthorized,
      _ => AdeleCredentialFailureKind.credentialAccessFailed,
    });
  } on Object {
    throw const AdeleCredentialFailure(
      AdeleCredentialFailureKind.credentialAccessFailed,
    );
  }
}

AdeleCredentialFailure _credentialFailure(Object? response) {
  if (response is Map<String, Object?> && response.length == 1) {
    final failure = response['failure'];
    for (final kind in AdeleCredentialFailureKind.values) {
      if (failure == kind.name) return AdeleCredentialFailure(kind);
    }
  }
  return const AdeleCredentialFailure(
    AdeleCredentialFailureKind.credentialAccessFailed,
  );
}

bool _validSecret(String value, [int maximumBytes = 2560]) {
  if (value.isEmpty || value.length > maximumBytes) return false;
  var bytes = 0;
  for (var i = 0; i < value.length; i++) {
    final unit = value.codeUnitAt(i);
    if (unit == 0 || (unit >= 0xdc00 && unit <= 0xdfff)) return false;
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++i == value.length) return false;
      final low = value.codeUnitAt(i);
      if (low < 0xdc00 || low > 0xdfff) return false;
      bytes += 4;
    } else {
      bytes += unit < 0x80 ? 1 : (unit < 0x800 ? 2 : 3);
    }
    if (bytes > maximumBytes) return false;
  }
  return true;
}
