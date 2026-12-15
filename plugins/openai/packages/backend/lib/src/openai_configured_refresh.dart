import 'dart:async';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';

import '../openai_model_provider_backend.dart';
import 'openai_configured_siwc.dart';
import 'openai_record_fields.dart';
import 'openai_siwc_configuration.dart';
import 'siwc_auth.dart';
import 'siwc_http.dart';
import 'siwc_store.dart';

/// Host control only: never advertised as a Capability or a frontend service.
const openAiConfigurationServiceId = 'dev.adele.openai.configuration';

/// Owns immutable configured revisions, not Settings or provider selection.
final class OpenAiConfiguredProviders {
  OpenAiConfiguredProviders({
    required this.router,
    required this.defaultConfigurationContext,
    required this.credentials,
    required this.publisher,
    required this.localState,
    required AdeleBackendRecords startupRecords,
    AdeleCredentialCapture? startupManagedCapture,
    void Function(String id, String code)? onRejected,
  }) {
    final manual = {
      for (final config in OpenAiApiKeyConfiguration.fromRecords(
        startupRecords,
        onRejected: onRejected,
      ))
        config.recordId: config,
    };
    final managed = _startupCreator = startupManagedCapture == null
        ? null
        : OpenAiSiwcCapture(startupManagedCapture);
    final ordinaryTypes = {
      for (final record in startupRecords.records)
        if (record['collection'] == openAiProviderCollection)
          record['id'] as String: record['type'],
    };
    final managedIds = <String>{};
    final conflicts = <String>{};
    for (final record
        in startupManagedCapture?.records ?? const <Map<String, Object>>[]) {
      if (record['collection'] != openAiProviderCollection) continue;
      final id = record['id'] as String;
      final type = record['type'];
      if (ordinaryTypes.containsKey(id) && ordinaryTypes[id] != type) {
        conflicts.add(id);
      }
      if (type == OpenAiSiwcConfiguration.recordType) managedIds.add(id);
    }
    for (final id in {...manual.keys, ...managedIds}.toList()..sort()) {
      if (conflicts.contains(id)) {
        onRejected?.call(id, 'openai_record_type_conflict');
        continue;
      }
      try {
        _current[id] = managedIds.contains(id)
            ? _createSiwc(managed!, id)
            : _createApiKey(manual[id]!);
      } on Object {
        onRejected?.call(id, 'openai_record_invalid_configuration');
      }
    }
    initialExposures = List.unmodifiable([
      for (final revision in _current.values) ...revision.exposures,
    ]);
  }

  final AdeleConfigurationContextRouter router;
  final String defaultConfigurationContext;
  final AdeleCredentialClient? credentials;
  final AdeleCapabilityPublisher? publisher;
  final BackendLocalStateService? localState;
  late final List<AdeleCapabilityExposure> initialExposures;
  final _current = <String, _ConfiguredRevision>{};
  final _revisions = <_ConfiguredRevision>{};
  final _draining = <_ConfiguredRevision>{};
  final _applies = <String, int>{};
  final _claims = <String, OpenAiSiwcControlClaim>{};
  OpenAiSiwcCapture? _startupCreator;
  final _cleaning = <Future<void>>{};
  Future<void> _serial = Future.value();
  Future<void>? _closing;
  bool _stopping = false;
  bool _publicationUncertain = false;
  bool _cleanupFailed = false;
  int _pending = 0;

  // Local lifecycle evidence, never included in control responses.
  int get activeRevisionCount => _current.length;
  int get drainingRevisionCount => _draining.length;

  bool siwcBusy(String recordId) =>
      _applies.containsKey(recordId) || _claims.containsKey(recordId);

  /// Read-only status can inspect a saved record without a current route,
  /// including after uncertain publication; it does not confer mutation rights.
  OpenAiSiwcConfiguration validateSiwcStatus(
    OpenAiSiwcCapture capture,
    String recordId,
  ) {
    if (_stopping) throw SiwcFailure.generationRetired;
    final selected = capture.select(recordId);
    final current = _current[recordId]?.configuration;
    if (current != null &&
        (current is! OpenAiSiwcConfiguration ||
            current.displayName != selected.displayName)) {
      throw SiwcFailure.staleConfiguration;
    }
    return selected;
  }

  /// The claim excludes same-record controls and applies from *admission*,
  /// including applies already queued but not yet capturing. Browser, storage
  /// and revocation work run outside the manager's publication queue.
  OpenAiSiwcControlClaim claimSiwc(String recordId) {
    if (_stopping) throw SiwcFailure.generationRetired;
    if (_publicationUncertain) throw SiwcFailure.staleConfiguration;
    if (siwcBusy(recordId) || _claims.length + _pending >= 32) {
      throw SiwcFailure.busy;
    }
    if (_current[recordId]?.siwc == null) throw SiwcFailure.staleConfiguration;
    if (credentials == null || publisher == null || localState == null) {
      throw SiwcFailure.notAuthorized;
    }
    return _claims[recordId] = OpenAiSiwcControlClaim._(this, recordId);
  }

  /// Drop the creator only after sending ready. If there are no instance leases
  /// this sends a reverse release; never await it on the receive loop.
  Future<void> releaseStartupCreator() async {
    final scope = _startupCreator;
    _startupCreator = null;
    if (scope != null) await _cleanup(scope.release);
  }

  /// Called asynchronously by the receive loop so reverse replies keep flowing.
  Future<void> handleControl(
    Map<Object?, Object?> command,
    void Function(Map<String, Object?>) send,
  ) async {
    final payload = command['payload'];
    final recordType = switch (command['method']) {
      'refreshConfiguredProvider' => openAiApiKeyProviderId,
      'refreshConfiguredSiwcProvider' => OpenAiSiwcConfiguration.recordType,
      _ => null,
    };
    final valid =
        command['kind'] == 'request' &&
        command.length == 6 &&
        command['requestId'] is int &&
        (command['requestId'] as int) >= 0 &&
        command['serviceId'] == openAiConfigurationServiceId &&
        command['configurationContext'] == defaultConfigurationContext &&
        !command.containsKey('hostInvocationContext') &&
        recordType != null &&
        payload is Map &&
        payload.length == 1 &&
        payload.containsKey('recordId');
    final result = valid
        ? await _enqueue(recordType, payload['recordId'])
        : _result('failed', 'invalid_request');
    send({
      'kind': command['kind'] == 'streamOpen' ? 'streamFailure' : 'response',
      'requestId': command['requestId'],
      if (command['kind'] != 'streamOpen') 'ok': true,
      if (command['kind'] != 'streamOpen') 'payload': result,
      if (command['kind'] == 'streamOpen')
        'error': {
          'code': 'invalid_request',
          'message': 'OpenAI configuration control requires a unary request.',
        },
    });
  }

  Future<Map<String, Object?>> _enqueue(String recordType, Object? recordId) {
    try {
      // Reuse the public bounded, portable record-identity grammar.
      AdeleBackendRecords([
        {
          'collection': 'providers',
          'type': recordType,
          'id': recordId,
          'values': <String, Object>{},
        },
      ]);
    } on Object {
      return Future.value(_result('failed', 'invalid_record_id'));
    }
    if (_stopping) return Future.value(_result('unavailable', 'shutdown'));
    if (_claims.containsKey(recordId)) {
      return Future.value(_result('unavailable', 'record_busy'));
    }
    if (_pending + _claims.length >= 32) {
      return Future.value(_result('unavailable', 'refresh_capacity'));
    }
    final id = recordId as String;
    _applies.update(id, (count) => count + 1, ifAbsent: () => 1);
    _pending++;
    final result = _serial.then((_) => _refresh(recordType, id)).whenComplete(
      () {
        _pending--;
        if (_applies.update(id, (count) => count - 1) == 0) _applies.remove(id);
      },
    );
    _serial = result.then<void>((_) {});
    return result;
  }

  Future<Map<String, Object?>> _refresh(
    String recordType,
    String recordId, {
    _ConfiguredRevision Function()? prepareSelected,
  }) async {
    if (_stopping) return _result('unavailable', 'shutdown');
    if (_publicationUncertain) {
      return _result('unavailable', 'publication_outcome_unknown');
    }
    if (credentials == null || publisher == null) {
      return _result('unavailable', 'host_grants_unavailable');
    }
    Future<void> Function()? releaseCapture;
    _ConfiguredRevision? candidate;
    final old = _current[recordId];
    if (old != null && old.recordType != recordType) {
      return _result('failed', 'record_type_mismatch');
    }
    var changingPublication = false;
    var status = 'failed';
    var code = 'refresh_failed';
    try {
      if (prepareSelected != null) {
        candidate = prepareSelected();
      } else {
        final capture = await credentials!.captureCurrentConfiguration();
        releaseCapture = capture.release;
        if (_stopping) throw const _RefreshOutcome('unavailable', 'shutdown');
        final records = capture.records
            .where(
              (record) =>
                  record['collection'] == 'providers' &&
                  record['id'] == recordId,
            )
            .toList();
        if (records.isEmpty && !capture.isComplete) {
          throw const _RefreshOutcome('failed', 'incomplete_observation');
        }
        if (records.isNotEmpty) {
          if (records.single['type'] != recordType) {
            throw const _RefreshOutcome('failed', 'record_type_mismatch');
          }
          // Equal ordinary values cannot establish unchanged credentials. Each
          // capture has one ownership scheme: a single API revision, or SIWC's
          // creator/selection/store leases (never a second counter over those).
          if (recordType == OpenAiSiwcConfiguration.recordType) {
            final scope = OpenAiSiwcCapture(capture);
            releaseCapture = scope.release;
            candidate = _createSiwc(scope, recordId);
          } else {
            final configurations = OpenAiApiKeyConfiguration.fromRecords(
              AdeleBackendRecords(records),
            );
            if (configurations.length != 1) {
              throw const _RefreshOutcome('failed', 'invalid_configuration');
            }
            candidate = _createApiKey(configurations.single, capture: capture);
            releaseCapture = null; // Transferred to the route's cleanup.
          }
        } else if (old == null) {
          throw const _RefreshOutcome('noChange', 'already_absent');
        }
      }

      // Adoption is lazy and preserves original exact registrations. A rejected
      // adoption must never take down a healthy startup route.
      if (old != null && old.publication == null) {
        old.publication = await publisher!.adoptAdvertised(old.exposures);
      }
      if (_stopping) throw const _RefreshOutcome('unavailable', 'shutdown');
      changingPublication = true;
      if (candidate == null) {
        await old!.publication!.retire();
        _current.remove(recordId);
        _retire(old);
        code = 'retired';
      } else {
        candidate.publication = old == null
            ? await publisher!.publish(candidate.exposures)
            : await old.publication!.replace(candidate.exposures);
        _current[recordId] = candidate;
        candidate =
            null; // The current map now owns the revision's scope lease.
        if (old != null) _retire(old);
        code = old == null ? 'added' : 'replaced';
      }
      status = _stopping ? 'unavailable' : 'applied';
      if (_stopping) code = 'shutdown';
    } on _RefreshOutcome catch (outcome) {
      status = outcome.status;
      code = outcome.code;
    } on AdeleCredentialFailure catch (failure) {
      status =
          failure.kind == AdeleCredentialFailureKind.generationUnavailable ||
              failure.kind == AdeleCredentialFailureKind.notAuthorized
          ? 'unavailable'
          : 'failed';
      code = _failureCode('credential_capture', failure.kind);
    } on AdeleCapabilityPublicationFailure catch (failure) {
      code = _failureCode('publication', failure.kind);
      final unknown =
          failure.kind == AdeleCapabilityPublicationFailureKind.outcomeUnknown;
      if (unknown) {
        // There is no authoritative reconciliation API for a lost publication
        // acknowledgement. Fence further mutations until generation shutdown.
        _publicationUncertain = true;
      }
      if (changingPublication &&
          old != null &&
          (old.publication!.isRetired || unknown)) {
        _current.remove(recordId);
        _retire(old);
      }
      status =
          unknown ||
              failure.kind ==
                  AdeleCapabilityPublicationFailureKind
                      .replacementUnavailable ||
              failure.kind ==
                  AdeleCapabilityPublicationFailureKind.staleGroup ||
              failure.kind ==
                  AdeleCapabilityPublicationFailureKind.generationUnavailable ||
              failure.kind == AdeleCapabilityPublicationFailureKind.notReady ||
              failure.kind ==
                  AdeleCapabilityPublicationFailureKind.notAuthorized
          ? 'unavailable'
          : 'failed';
    } on Object {
      // Neither configuration values nor native exceptions cross this boundary.
      code = 'refresh_failed';
    } finally {
      // An uncertain publication may already have admitted candidate work. Its
      // route must drain independently, just like the superseded revision.
      if (candidate != null) {
        if (prepareSelected != null) {
          unawaited(candidate.siwc!.fenceDataPlane());
        }
        unawaited(_retire(candidate));
      }
      if (releaseCapture != null) await _cleanup(releaseCapture);
    }
    return _result(
      _stopping ? 'unavailable' : status,
      _stopping ? 'shutdown' : code,
    );
  }

  _ConfiguredRevision _createApiKey(
    OpenAiApiKeyConfiguration configuration, {
    AdeleCredentialCapture? capture,
  }) {
    Future<String> read() => capture == null
        ? configuration.readCredential(credentials)
        : capture.readCredential(
            collection: 'providers',
            recordType: openAiApiKeyProviderId,
            recordId: configuration.recordId,
            slot: 'api-key',
          );
    final inference = OpenAiConfiguredModelProvider(
      configuration: configuration,
      readCredential: read,
    );
    final catalog = OpenAiConfiguredModelCatalog(
      configuration: configuration,
      readCredential: read,
    );
    return _register(
      configuration,
      openAiApiKeyProviderId,
      inference,
      catalog,
      stopCatalog: catalog.close,
      dispose: () async {
        inference.clearComparisons();
        catalog.close();
        await capture?.release();
      },
    );
  }

  _ConfiguredRevision _createSiwc(
    OpenAiSiwcCapture scope,
    String id, {
    OpenAiSiwcLifecycle? lifecycle,
    SiwcFailure? pinnedFailure,
  }) {
    final state = localState;
    if (state == null) {
      throw const _RefreshOutcome('unavailable', 'host_grants_unavailable');
    }
    final OpenAiConfiguredSiwc instance;
    try {
      instance = OpenAiConfiguredSiwc(
        capture: scope,
        recordId: id,
        localState: state,
        lifecycle: lifecycle,
        pinnedFailure: pinnedFailure,
      );
    } on SiwcFailure catch (failure) {
      if (failure == SiwcFailure.invalidStoredState) {
        throw const _RefreshOutcome('failed', 'invalid_configuration');
      }
      rethrow;
    }
    try {
      return _register(
        instance.configuration,
        OpenAiSiwcConfiguration.recordType,
        instance.inference,
        instance.catalog,
        siwc: instance,
        stopCatalog: instance.catalog.close,
        dispose: instance.close,
      );
    } catch (_) {
      // The selection exists even if synchronous route registration failed.
      unawaited(_cleanup(instance.close));
      rethrow;
    }
  }

  _ConfiguredRevision _register(
    OpenAiRecordConfiguration configuration,
    String recordType,
    ModelProviderService inference,
    ModelCatalogService catalog, {
    OpenAiConfiguredSiwc? siwc,
    required void Function() stopCatalog,
    required Future<void> Function() dispose,
  }) {
    final route = router.registerContext(
      services: {
        modelProviderServiceId: ModelProviderServiceDispatcher(inference),
        modelCatalogServiceId: ModelCatalogServiceDispatcher(catalog),
      },
    );
    final revision = _ConfiguredRevision(
      configuration,
      recordType,
      route,
      siwc,
      stopCatalog,
      dispose,
    );
    _revisions.add(revision);
    return revision;
  }

  Future<void> _retire(_ConfiguredRevision revision) {
    if (revision.drain != null) return revision.drain!;
    _draining.add(revision);
    // Retirement fences admission synchronously, but never waits in the refresh
    // queue for an admitted HTTP operation or a paused stream to finish.
    return revision.drain = revision.route
        .retire()
        .catchError((Object _) {
          _cleanupFailed = true;
        })
        .then((_) async {
          // The last caller can cancel while a shared rotation is still
          // settling. Normal route drain must not abandon that reservation.
          final instance = revision.siwc;
          if (!_stopping && instance != null) await instance.fenceDataPlane();
          await _cleanup(revision.dispose);
          _draining.remove(revision);
          _revisions.remove(revision);
        });
  }

  Future<void> _cleanup(Future<void> Function() release) {
    final done = Future.sync(release).catchError((Object _) {
      _cleanupFailed = true;
    });
    _cleaning.add(done);
    return done.whenComplete(() => _cleaning.remove(done));
  }

  Map<String, Object?> _result(String status, String code) => {
    'status': status,
    'code': code,
    'cleanupPending':
        _draining.isNotEmpty || _cleaning.isNotEmpty || _cleanupFailed,
  };

  /// The receive loop must revoke its host multiplexer before awaiting this.
  /// Shutdown, unlike replacement, cancels streams and pending catalog results.
  Future<void> close() {
    if (_closing != null) return _closing!;
    _stopping = true;
    for (final revision in _revisions) {
      revision.stopCatalog();
      if (revision.siwc case final instance?) {
        unawaited(_cleanup(instance.close));
      }
    }
    return _closing = () async {
      await Future.wait([_cleanup(router.close), releaseStartupCreator()]);
      await _serial;
      for (final revision in _current.values) {
        _retire(revision);
      }
      _current.clear();
      await Future.wait([for (final revision in _draining) revision.drain!]);
      await Future.wait(_cleaning);
    }();
  }
}

/// Backend-local, one-record control admission. Does not own the capture's
/// creator reference. A released claim cannot validate, fence or publish.
final class OpenAiSiwcControlClaim {
  OpenAiSiwcControlClaim._(this._manager, this.recordId);

  final OpenAiConfiguredProviders _manager;
  final String recordId;
  OpenAiSiwcCapture? _capture;
  Future<void>? _fence;
  bool _fenced = false, _released = false, _publishing = false, _used = false;

  void checkLive() {
    if (_manager._stopping) throw SiwcFailure.generationRetired;
    if (_manager._publicationUncertain) throw SiwcFailure.staleConfiguration;
    if (_released || !identical(_manager._claims[recordId], this)) {
      throw SiwcFailure.staleConfiguration;
    }
  }

  OpenAiSiwcConfiguration select(
    OpenAiSiwcCapture capture, {
    bool afterAssociationChange = false,
  }) {
    checkLive();
    if (_used ||
        (_capture != null &&
            (!afterAssociationChange ||
                !_fenced ||
                identical(capture, _capture)))) {
      throw SiwcFailure.staleConfiguration;
    }
    final configuration = _manager.validateSiwcStatus(capture, recordId);
    _capture = capture;
    return configuration;
  }

  /// Fence every admitted revision, including one an ordinary apply has
  /// already retired but whose model stream/catalog request is still draining.
  /// No await separates the individual local fences.
  Future<void> fence() {
    checkLive();
    final capture = _capture;
    if (capture == null) throw SiwcFailure.staleConfiguration;
    _manager.validateSiwcStatus(capture, recordId);
    return _fence ??=
        Future.wait([
          for (final revision in _manager._revisions)
            if (revision.configuration.recordId == recordId &&
                revision.siwc != null)
              revision.siwc!.fenceDataPlane(),
        ]).then((_) {
          checkLive();
          _fenced = true;
        });
  }

  /// Takes ownership of the committed owner, including on failure. It must
  /// come from a store on the selected capture; no re-open on first demand.
  Future<Map<String, Object?>> publish(SiwcAuth owner) => _publish(owner, null);

  Future<Map<String, Object?>> publishFailure(SiwcFailure reason) =>
      _publish(null, reason);

  Future<Map<String, Object?>> _publish(
    SiwcAuth? owner,
    SiwcFailure? reason,
  ) async {
    var handedOff = false, admitted = false;
    try {
      if (_manager._publicationUncertain) {
        return _manager._result('unavailable', 'publication_outcome_unknown');
      }
      checkLive();
      final capture = _capture;
      if (capture == null ||
          !_fenced ||
          _used ||
          (owner != null && !owner.isSelectedBy(capture, recordId))) {
        throw SiwcFailure.staleConfiguration;
      }
      _manager.validateSiwcStatus(capture, recordId);
      admitted = _used = _publishing = true;
      final lifecycle = owner == null ? null : OpenAiSiwcLifecycle(owner);
      // A reconciled observation may not have been consumed by a mutation.
      // Release that evidence, never the exact store now owned by the route.
      if (owner != null) await owner.releaseSelection();
      final result = _manager._serial.then(
        (_) => _manager._refresh(
          OpenAiSiwcConfiguration.recordType,
          recordId,
          prepareSelected: () {
            checkLive();
            final candidate = _manager._createSiwc(
              capture,
              recordId,
              lifecycle: lifecycle,
              pinnedFailure: reason,
            );
            handedOff = true;
            return candidate;
          },
        ),
      );
      _manager._serial = result.then<void>((_) {});
      return await result;
    } finally {
      if (!handedOff && owner != null) await _manager._cleanup(owner.retire);
      if (admitted) {
        _publishing = false;
        if (_released) _manager._claims.remove(recordId);
      }
    }
  }

  void release() {
    if (_released) return;
    _released = true;
    if (!_publishing) _manager._claims.remove(recordId);
  }
}

final class _RefreshOutcome implements Exception {
  const _RefreshOutcome(this.status, this.code);
  final String status;
  final String code;
}

String _failureCode(String prefix, Enum kind) =>
    '${prefix}_${kind.name}'.replaceAllMapped(
      RegExp('[A-Z]'),
      (match) => '_${match[0]!.toLowerCase()}',
    );

final class _ConfiguredRevision {
  _ConfiguredRevision(
    this.configuration,
    this.recordType,
    this.route,
    this.siwc,
    this.stopCatalog,
    this.dispose,
  );

  final OpenAiRecordConfiguration configuration;
  final String recordType;
  final AdeleConfigurationContextRegistration route;
  final OpenAiConfiguredSiwc? siwc;
  final void Function() stopCatalog;
  final Future<void> Function() dispose;
  AdelePublishedCapabilityGroup? publication;
  Future<void>? drain;

  List<AdeleCapabilityExposure> get exposures => [
    AdeleCapabilityExposure(
      providerId: configuration.providerId.value,
      capabilityId: modelProviderCapability.id.value,
      capabilityMajorVersion: modelProviderCapability.majorVersion,
      serviceId: modelProviderServiceId,
      displayName: configuration.displayName,
      configurationContext: route.configurationContext,
    ),
    AdeleCapabilityExposure(
      providerId: configuration.catalogProviderId.value,
      capabilityId: modelCatalogCapability.id.value,
      capabilityMajorVersion: modelCatalogCapability.majorVersion,
      serviceId: modelCatalogServiceId,
      displayName: configuration.displayName,
      configurationContext: route.configurationContext,
      association: AdeleProviderAssociation(
        capabilityId: modelProviderCapability.id.value,
        capabilityMajorVersion: modelProviderCapability.majorVersion,
        providerId: configuration.providerId.value,
      ),
    ),
  ];
}
