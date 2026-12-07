import 'dart:async';
import 'dart:io';

import 'package:adele_plugin_backend_support/backend_local_state.dart';

import '../openai_model_provider_backend.dart';
import 'openai_siwc_configuration.dart';
import 'siwc_auth.dart';
import 'siwc_host_id.dart';
import 'siwc_http.dart';
import 'siwc_store.dart';

/// A service pair for one immutable executable revision. The route manager
/// owns publication and decides when this instance can be closed.
final class OpenAiConfiguredSiwc {
  factory OpenAiConfiguredSiwc({
    required OpenAiSiwcCapture capture,
    required String recordId,
    required BackendLocalStateService localState,
    SiwcHttp Function()? createHttp,
    HttpClient Function()? createInferenceClient,
    DateTime Function() now = DateTime.now,
  }) {
    final config = capture.select(recordId);
    final catalogHttp = createHttp?.call() ?? SiwcHttp();
    HttpClient? client;
    try {
      client = createInferenceClient?.call() ?? HttpClient();
      final owner = _ConfiguredOwner(
        capture.retain(config),
        localState,
        createHttp,
        now,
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
  _ConfiguredOwner(this.selection, this.localState, this.createHttp, this.now);

  final OpenAiSiwcSelection selection;
  final BackendLocalStateService localState;
  final SiwcHttp Function()? createHttp;
  final DateTime Function() now;
  SiwcAuth? _owner;
  SiwcManagedStore? _openingStore;
  Future<SiwcAuthBinding>? _binding;
  bool _closed = false;

  void _checkLive() {
    if (_closed) throw SiwcFailure.generationRetired;
    selection.checkLive();
  }

  @override
  Future<SiwcAuthBinding> selectBinding() {
    if (_closed) throw SiwcFailure.generationRetired;
    return _binding ??= _open();
  }

  Future<SiwcAuthBinding> _open() async {
    try {
      _checkLive();
      final host = await resolveSiwcHostId(localState, checkLive: _checkLive);
      _checkLive();
      final store = _openingStore = selection.openStore(hostId: host);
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
        await selection.release();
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
      selection.release(), // A sole remaining store may now close the capture.
      if (_owner case final owner?) owner.retire(),
      if (_openingStore case final store?) store.close(),
    ]).whenComplete(() => _owner = null);
  }
}
