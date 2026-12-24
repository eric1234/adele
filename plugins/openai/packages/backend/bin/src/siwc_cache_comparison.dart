import 'dart:async';

import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_catalog_projection.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

import 'cache_comparison.dart';

/// Close only the dedicated probe transport, never the sign-out owner.
Future<void> runSiwcCacheComparison(
  SiwcHttp http,
  SiwcAuthBinding binding,
  SiwcSession session, {
  required Future<bool> Function(String) confirm,
  required Future<void> cancelled,
  required void Function(String) onDiagnostic,
  bool sessionIdHeader = false,
  Timer Function(Duration, void Function()) startTimer = Timer.new,
}) async {
  unawaited(cancelled.then((_) => http.close()));
  if (!await confirm('Run cache comparison')) return;
  // Never acquire a replacement grant, even for a normal token rotation.
  String authorize() => binding.accessToken(session);
  Future<void> validate() => binding.validate(session);
  authorize();
  final catalog = await http.getModels(
    authorize,
    validate: validate,
    cancelled: cancelled,
  );
  selectSiwcCatalogModel(
    projectSiwcCatalog(catalog, session),
    model: cacheComparisonModel,
  );
  await runCachePair(
    http,
    apiKey: false,
    probeId: sessionIdHeader ? SiwcProbeSessionId.fresh() : null,
    authorize: authorize,
    validate: validate,
    containsPrivateValue: session.containsPrivateValue,
    safeModelId: session.safeModelId,
    cancelled: cancelled,
    onDiagnostic: onDiagnostic,
    startTimer: startTimer,
  );
}
