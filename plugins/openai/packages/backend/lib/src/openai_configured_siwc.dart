import 'dart:async';
import 'dart:io';

import 'package:adele_plugin_backend_support/backend_local_state.dart';

import '../openai_model_provider_backend.dart';
import 'openai_siwc_configuration.dart';
import 'siwc_auth.dart';
import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_store.dart';

/// Select the lifecycle synchronously at ownership handoff, before publication
/// waits in the manager's queue. The two services must use this exact binding.
final class OpenAiSiwcLifecycle {
  OpenAiSiwcLifecycle(this.owner) : binding = owner.bind();
  final SiwcAuth owner;
  final SiwcAuthBinding binding;
}

/// A service pair for one immutable executable revision. The route manager
/// owns publication and decides when this instance can be closed.
final class OpenAiConfiguredSiwc {
  factory OpenAiConfiguredSiwc({
    required OpenAiSiwcCapture capture,
    required String recordId,
    required BackendLocalStateService localState,
    OpenAiSiwcLifecycle? lifecycle,
    SiwcFailure? pinnedFailure,
    SiwcHttp Function()? createHttp,
    HttpClient Function()? createInferenceClient,
    DateTime Function() now = DateTime.now,
  }) {
    final config = capture.select(recordId);
    if (lifecycle != null &&
        (pinnedFailure != null ||
            !lifecycle.owner.isSelectedBy(capture, recordId))) {
      throw SiwcFailure.staleConfiguration;
    }
    final catalogHttp = createHttp?.call() ?? SiwcHttp();
    HttpClient? client;
    try {
      client = createInferenceClient?.call() ?? HttpClient();
      final owner = _ConfiguredOwner(
        pinnedFailure == null ? capture.retain(config) : null,
        localState,
        createHttp,
        now,
        lifecycle,
        pinnedFailure,
      );
      return OpenAiConfiguredSiwc._(config, owner, client, catalogHttp);
    } catch (_) {
      client?.close(force: true);
      catalogHttp.close();
      rethrow;
    }
  }

  OpenAiConfiguredSiwc._(
    this.configuration,
    this._owner,
    this._client,
    this._catalogHttp,
  ) : inference = OpenAiModelProvider.siwc(
        authorization: _owner,
        httpClient: _client,
      ),
      catalog = SiwcModelCatalog(_owner, http: _catalogHttp);

  final OpenAiSiwcConfiguration configuration;
  final OpenAiModelProvider inference;
  final SiwcModelCatalog catalog;
  final _ConfiguredOwner _owner;
  final HttpClient _client;
  final SiwcHttp _catalogHttp;
  Future<void>? _closing;

  /// No future demand may open or borrow this lifecycle, even if the route is
  /// still advertised. Join credential settlement, not model/catalog streams.
  Future<void> fenceDataPlane() => _owner.fenceDataPlane();

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    try {
      catalog.close();
      inference.close();
      _catalogHttp.close();
      _client.close(force: true);
    } finally {
      await _owner.close();
    }
  }
}

final class _ConfiguredOwner implements SiwcBindingSource {
  _ConfiguredOwner(
    this.selection,
    this.localState,
    this.createHttp,
    this.now,
    OpenAiSiwcLifecycle? lifecycle,
    this._failure,
  ) : _owner = lifecycle?.owner,
      _binding = lifecycle == null ? null : Future.value(lifecycle.binding);

  // A permanent failure needs neither protected authority nor a capture slot.
  final OpenAiSiwcSelection? selection;
  final BackendLocalStateService localState;
  final SiwcHttp Function()? createHttp;
  final DateTime Function() now;
  SiwcAuth? _owner;
  final SiwcFailure? _failure;
  SiwcManagedStore? _openingStore;
  Future<SiwcAuthBinding>? _binding;
  bool _closed = false;
  bool _fenced = false;

  void _checkLive() {
    if (_closed) throw SiwcFailure.generationRetired;
    if (_fenced) throw SiwcFailure.sessionChanged;
    selection?.checkLive();
  }

  @override
  Future<SiwcAuthBinding> selectBinding() {
    if (_closed) throw SiwcFailure.generationRetired;
    if (_fenced) throw SiwcFailure.sessionChanged;
    if (_failure case final failure?) throw failure;
    return _binding ??= _open();
  }

  Future<void> fenceDataPlane() {
    _fenced = true;
    // An opening has not acquired or reserved credentials yet. Its liveness
    // check will discard it; do not wait on a location or keyring prompt.
    return _owner?.fenceDataPlane() ?? Future.value();
  }

  Future<SiwcAuthBinding> _open() async {
    try {
      _checkLive();
      final host = await resolveSiwcHostId(localState, checkLive: _checkLive);
      _checkLive();
      final store = _openingStore = selection!.openStore(hostId: host);
      final owner = await SiwcAuth.open(
        store,
        http: createHttp?.call(),
        now: now,
      );
      try {
        _checkLive();
        _owner = owner;
        return owner.bind(); // Once only, including a signed-out lifecycle.
      } catch (_) {
        await owner.retire();
        rethrow;
      }
    } catch (error) {
      // open takes ownership, including on failure. Also cover construction
      // failure before that handoff. Never substitute a new capture.
      var failure = error is SiwcFailure
          ? error
          : SiwcFailure.storageUnavailable;
      try {
        await _openingStore?.close();
      } catch (_) {
        failure = SiwcFailure.settlementUnconfirmed;
      }
      if (!_closed &&
          (failure == SiwcFailure.busy ||
              failure == SiwcFailure.storageUnavailable ||
              failure == SiwcFailure.hostIdentity)) {
        _binding = null; // Only subsequent explicit demand may try again.
      } else {
        await selection?.release();
      }
      throw failure;
    } finally {
      _openingStore = null;
    }
  }

  Future<void> close() {
    _closed = true;
    _binding = null;
    return Future.wait<void>([
      if (selection case final selected?) selected.release(),
      if (_owner case final owner?) owner.retire(),
      if (_openingStore case final store?) store.close(),
    ]).whenComplete(() => _owner = null);
  }
}
