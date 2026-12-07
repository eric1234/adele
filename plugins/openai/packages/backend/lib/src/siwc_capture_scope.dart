part of 'siwc_store.dart';

/// Takes ownership of one genuine host capture. Selection inspects its original
/// nonsecret records only; it never reads protected storage or recaptures.
final class OpenAiSiwcCapture with _CaptureLease {
  OpenAiSiwcCapture(AdeleCredentialCapture capture) : _raw = capture {
    // An ownership transfer cannot be repeated to create an independent lease
    // counter or ticket budget over the same underlying capture.
    if (_owned[capture] != null) throw SiwcFailure.staleConfiguration;
    _owned[capture] = true;
  }

  static final _owned = Expando<bool>();
  final AdeleCredentialCapture _raw;
  @override
  OpenAiSiwcCapture get _scope => this;
  int _owners = 1;
  int _tickets = 0;
  SiwcFailure? _generationFailure;
  final _staleRecords = <String>{};
  final _rejected = <String>{};
  late final _records = {
    for (final config in OpenAiSiwcConfiguration.fromRecords(
      AdeleBackendRecords(_raw.records),
      onRejected: (id, _) => _rejected.add(id),
    ))
      config.recordId: config,
  };

  OpenAiSiwcConfiguration select(String recordId) {
    if (_released != null) throw SiwcFailure.generationRetired;
    _credential(recordId); // A fenced capture isn't evidence of absence either.
    final configuration = _records[recordId];
    if (configuration == null) {
      if (_rejected.contains(recordId)) throw SiwcFailure.invalidStoredState;
      // Omitted is not confirmed absent, but an unrelated omission doesn't
      // invalidate an exact, present and independently validated selection.
      throw _raw.isComplete
          ? SiwcFailure.notConfigured
          : SiwcFailure.staleConfiguration;
    }
    return configuration;
  }

  /// A matching ID is insufficient: a value from a different capture (or
  /// parsed from ordinary records) cannot be combined with this authority.
  OpenAiSiwcSelection retain(OpenAiSiwcConfiguration configuration) {
    if (!identical(select(configuration.recordId), configuration)) {
      throw SiwcFailure.staleConfiguration;
    }
    _owners++;
    return OpenAiSiwcSelection._(this, configuration);
  }

  bool ownsStore(SiwcStore store, String recordId) =>
      store is SiwcManagedStore &&
      identical(store._scope, this) &&
      store.recordId == recordId;

  AdeleManagedCredential _credential(String recordId) {
    if (_generationFailure case final reason?) throw reason;
    if (_staleRecords.contains(recordId)) throw SiwcFailure.staleConfiguration;
    try {
      return _raw.managedCredential(
        collection: OpenAiSiwcConfiguration.collection,
        recordType: OpenAiSiwcConfiguration.recordType,
        recordId: recordId,
        slot: OpenAiSiwcConfiguration.slot,
      );
    } on AdeleManagedCredentialFailure catch (error) {
      throw _failure(error.kind.name);
    }
  }

  void _take() {
    if (_tickets >= AdeleManagedCredential.maxConcurrentRequestsPerCapture) {
      throw SiwcFailure.busy;
    }
    _tickets++;
  }

  Future<void> _drop() =>
      --_owners == 0 ? _mapped(_raw.release, settling: true) : Future.value();
}

/// One locally retained selection. Only its stores own observations and
/// reservations; the selection itself performs no managed host operation.
final class OpenAiSiwcSelection with _CaptureLease {
  OpenAiSiwcSelection._(this._scope, this.configuration);

  @override
  final OpenAiSiwcCapture _scope;
  final OpenAiSiwcConfiguration configuration;

  void checkLive() {
    if (_released != null) throw SiwcFailure.generationRetired;
    _scope._credential(configuration.recordId);
  }

  SiwcManagedStore openStore({required String hostId}) {
    checkLive();
    if (!validSiwcHostId(hostId)) throw SiwcFailure.invalidStoredState;
    _scope._owners++;
    return SiwcManagedStore._(_scope, configuration.recordId, hostId);
  }

  /// Missing identity cannot validate ready contents, but is not needed to
  /// observe absence or interruption. This path cannot reserve or establish.
  Future<SiwcProtectedState?> observeLocal(String? existingHostId) async {
    checkLive();
    _scope._owners++;
    final store = SiwcManagedStore._(
      _scope,
      configuration.recordId,
      existingHostId,
    );
    try {
      final observation = await store.observe();
      try {
        return observation.state;
      } finally {
        await observation.release();
      }
    } finally {
      await store.close();
    }
  }
}

mixin _CaptureLease {
  OpenAiSiwcCapture get _scope;
  Future<void>? _released;

  /// Drops only this reference. Independent selections can still create stores,
  /// including after a failed initialization closed its previous store.
  Future<void> release() {
    if (_released case final pending?) return pending;
    final done = Completer<void>();
    _released = done.future;
    done.complete(_scope._drop());
    return done.future;
  }
}
