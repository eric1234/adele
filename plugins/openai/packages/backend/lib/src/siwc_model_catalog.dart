import 'dart:async';

import 'package:adele_model_provider/adele_model_catalog.dart';

import 'siwc_auth.dart';
import 'siwc_catalog_projection.dart';
import 'siwc_http.dart';

/// One finite observation per call. Neither disposal nor failed discovery has
/// authority to change the shared registration, credentials or billing route.
final class SiwcModelCatalog implements ModelCatalogService {
  SiwcModelCatalog(this._source, {SiwcHttp? http}) : _http = http ?? SiwcHttp();

  final SiwcBindingSource _source;
  final SiwcHttp _http;
  final _operations = <Completer<void>>{};
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    for (final operation in _operations) {
      operation.complete();
    }
  }

  @override
  Future<ModelCatalogSnapshot> listModels() async {
    if (_closed) throw _unavailable;
    final stop = Completer<void>();
    _operations.add(stop);
    // Stop waiting promptly without cancelling the owner's protected operation.
    Future<T> whileOpen<T>(Future<T> work) => Future.any([
      work,
      stop.future.then<T>((_) => throw SiwcFailure.cancelled),
    ]);
    try {
      final selected = _source.selectBinding();
      final binding = selected is Future<SiwcAuthBinding>
          ? await whileOpen(selected)
          : selected;
      if (_closed) throw SiwcFailure.cancelled;
      final session = await whileOpen(binding.acquire());
      String authorize() {
        if (_closed) throw SiwcFailure.cancelled;
        return binding.accessToken(session);
      }

      authorize();
      final body = await _http.getModels(
        authorize,
        validate: () => binding.validate(session),
        cancelled: stop.future,
      );
      if (_closed) throw SiwcFailure.cancelled;
      final snapshot = projectSiwcCatalog(body, session);
      await whileOpen(binding.validate(session));
      // No await between this local fence and publication. Even same-lifecycle
      // rotation invalidates the observation of the old credential snapshot.
      authorize();
      return snapshot;
    } on SiwcFailure catch (reason) {
      throw _closed ? _unavailable : _catalogFailure(reason);
    } finally {
      _operations.remove(stop);
    }
  }
}

const _unavailable = ModelCatalogFailure(
  code: 'unavailable',
  message:
      'This SIWC catalog or its authenticated lifecycle is no longer available.',
);

ModelCatalogFailure _catalogFailure(SiwcFailure failure) => switch (failure) {
  SiwcFailure.cancelled || SiwcFailure.sessionChanged => _unavailable,
  SiwcFailure.permission => const ModelCatalogFailure(
    code: 'authentication',
    message: 'ChatGPT plan use is not authorized for this catalog.',
  ),
  SiwcFailure.authenticationRequired ||
  SiwcFailure.credentialRejected ||
  SiwcFailure.invalidGrant ||
  SiwcFailure.invalidRefreshToken ||
  SiwcFailure.refreshTokenExpired ||
  SiwcFailure.tokenExpired ||
  SiwcFailure.refreshTokenInvalidated ||
  SiwcFailure.refreshTokenReused ||
  SiwcFailure.invalidClient ||
  SiwcFailure.invalidIdentity ||
  SiwcFailure.rotationUncertain => const ModelCatalogFailure(
    code: 'authentication',
    message: 'A valid SIWC session is required for model discovery.',
  ),
  SiwcFailure.hostIdentity => const ModelCatalogFailure(
    code: 'unavailable',
    message: 'The SIWC installation identity is unavailable.',
  ),
  SiwcFailure.notAuthorized ||
  SiwcFailure.notConfigured ||
  SiwcFailure.missingLocally ||
  SiwcFailure.invalidStoredState ||
  SiwcFailure.storageUnavailable ||
  SiwcFailure.settlementUnconfirmed ||
  SiwcFailure.staleConfiguration ||
  SiwcFailure.staleObservation ||
  SiwcFailure.generationRetired ||
  SiwcFailure.recoveryRequired ||
  SiwcFailure.reconciliationRequired => ModelCatalogFailure(
    code: 'unavailable',
    message:
        'SIWC credential storage cannot authorize discovery (${failure.name}).',
  ),
  SiwcFailure.busy ||
  SiwcFailure.refreshTooEarly ||
  SiwcFailure.temporary => const ModelCatalogFailure(
    code: 'unavailable',
    message:
        'SIWC authorization or model discovery is temporarily unavailable.',
  ),
  SiwcFailure.rateLimited => const ModelCatalogFailure(
    code: 'rate_limited',
    message: 'SIWC model discovery or plan usage is rate limited.',
  ),
  SiwcFailure.network || SiwcFailure.deadline => const ModelCatalogFailure(
    code: 'transport',
    message:
        'The SIWC model catalog transport failed or exceeded its deadline.',
  ),
  SiwcFailure.unsupported => const ModelCatalogFailure(
    code: 'unsupported_discovery',
    message: 'Model discovery is unsupported on this SIWC route.',
  ),
  SiwcFailure.malformedResponse => const ModelCatalogFailure(
    code: 'malformed_response',
    message: 'SIWC returned an invalid or oversized response.',
  ),
  _ => const ModelCatalogFailure(
    code: 'provider_failure',
    message: 'SIWC could not complete the model catalog request.',
  ),
};
