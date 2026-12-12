import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_catalog_projection.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

/// One opt-in, foreground validation. Only the authentication owner rotates
/// credentials; it stays alive for sign-out even when this consumer stops.
final class SiwcTextValidation {
  SiwcTextValidation({SiwcHttp? catalogHttp}) : _catalogHttp = catalogHttp;

  final SiwcHttp? _catalogHttp;
  final _stopped = Completer<SiwcFailure>();
  SiwcModelCatalog? _catalog;
  OpenAiModelProvider? _provider;

  void cancel() => _stop(SiwcFailure.cancelled);

  void _stop(SiwcFailure reason) {
    if (_stopped.isCompleted) return;
    _stopped.complete(reason);
    _provider?.close();
    _catalog?.close();
  }

  Future<T> _interruptible<T>(Future<T> work) =>
      Future.any([work, _stopped.future.then<T>((reason) => throw reason)]);

  Future<void> run(
    SiwcAuth auth,
    SiwcSession initial, {
    required bool requireRenewal,
    required void Function(String) onDiagnostic,
    String? model,
    DateTime Function() now = DateTime.now,
    HttpClient? httpClient,
    Duration maxWait = const Duration(minutes: 65),
    Duration operationDeadline = const Duration(minutes: 3),
  }) async {
    var stage = requireRenewal ? 'renewal' : 'discovery';
    void report(String condition) => onDiagnostic(
      '${requireRenewal ? 'Renewal' : 'Catalog'} validation: stage=$stage condition=$condition',
    );
    Never reject(String condition, SiwcFailure failure) {
      report(condition);
      throw failure;
    }

    final revision = auth.revision;
    final binding = auth.bind();
    Timer? wake, deadline;
    try {
      if (_stopped.isCompleted) throw await _stopped.future;
      if (!initial.planAuthorized) throw SiwcFailure.permission;
      final due = auth.renewalAt;
      if (initial.refreshToken == null || due == null) {
        reject('not-renewable', SiwcFailure.unsupported);
      }
      if (requireRenewal) {
        final delay = due.difference(now());
        if (delay > maxWait) {
          reject('window-beyond-limit', SiwcFailure.deadline);
        }
        if (delay > Duration.zero) {
          report('waiting seconds=${delay.inSeconds}');
          final ready = Completer<void>();
          // Round the window up, not down to a millisecond *before* it is due.
          wake = Timer(
            Duration(milliseconds: (delay.inMicroseconds + 999) ~/ 1000),
            ready.complete,
          );
          await _interruptible(ready.future);
        }
        if (_stopped.isCompleted) throw await _stopped.future;
        if (now().isBefore(due)) reject('not-yet-due', SiwcFailure.incomplete);
      }
      deadline = Timer(operationDeadline, () => _stop(SiwcFailure.deadline));
      report('acquiring');
      final current = await _interruptible(binding.acquire());
      if (_stopped.isCompleted) throw await _stopped.future;
      // A too-early rejection may leave the original bearer usable. That is
      // not evidence that credentials were replaced. Never loop or force it.
      final published = auth.revision;
      if (requireRenewal) {
        if (published <= revision || identical(current, initial)) {
          reject('revision-not-advanced', SiwcFailure.incomplete);
        }
        report('replacement-published');
      } else {
        final size = current.measureCredentialBytes();
        report(
          'active-sample utf8-bytes access=${size.access} refresh=${size.refresh} '
          'id-token=${size.id} registration=${size.registration} continuity=${size.continuity} '
          'grant-and-lifetime=${size.grant} compact-json-overhead=${size.overhead} '
          'estimated-total=${size.total} excludes-host-envelope-and-cleanup-state',
        );
      }

      stage = 'discovery';
      final catalog = _catalog = SiwcModelCatalog(binding, http: _catalogHttp);
      final snapshot = await _interruptible(catalog.listModels());
      if (_stopped.isCompleted) throw await _stopped.future;
      binding.accessToken(current);
      if (!requireRenewal) {
        final rows = snapshot.models;
        final known = rows
            .where((m) => m.supportedReasoningEfforts != null)
            .length;
        report(
          'visible=${rows.length} known-efforts=$known unknown-efforts=${rows.length - known}',
        );
        for (final row in rows) {
          final label = row.displayName;
          if (!initial.safeModelId(row.modelId) ||
              (label != null && initial.containsPrivateValue(label))) {
            reject('invalid-model-metadata', SiwcFailure.malformedResponse);
          }
          report(
            'model=${row.modelId} display-name=${jsonEncode(label)} '
            'explicit-efforts=${row.supportedReasoningEfforts?.values.join(',') ?? 'unknown'}',
          );
        }
      }
      final selected = selectSiwcCatalogModel(
        snapshot,
        model: model,
        preferredModel: 'gpt-6.2-sol',
      );
      // Do not log even a syntactically safe identifier that reflects either
      // the old or the replacement credential. Catalog diagnostics are off.
      if (!initial.safeModelId(selected)) {
        reject('invalid-model', SiwcFailure.malformedResponse);
      }
      if (auth.renewalAt case final due?
          when requireRenewal && !now().isBefore(due)) {
        reject('replacement-already-due', SiwcFailure.incomplete);
      }
      stage = 'inference';
      final provider = _provider = OpenAiModelProvider.siwc(
        authorization: binding,
        httpClient: httpClient,
      );
      report('request-start requested=$selected');
      final request = ModelProviderRequest(
        historicalReplay: const [],
        model: selected,
        instructions: '',
        input: [
          ModelProviderInput(
            kind: ModelProviderInputKind.message,
            message: ModelProviderMessage(
              role: ModelProviderMessageRole.user,
              content: [
                ModelProviderContent(
                  kind: ModelProviderContentKind.text,
                  text: 'Say exactly: Hello, world!',
                ),
              ],
            ),
            toolProposal: null,
            toolOutcome: null,
            itemId: null,
            nativeMetadata: null,
          ),
        ],
        tools: const [],
        toolChoice: ModelProviderToolChoice.none,
        maxOutputTokens: null,
        reasoningEffort: null,
        providerOptions: const {},
        nativeState: null,
        affinity: null,
      );
      var hasAnswer = false;
      ModelProviderTerminal? terminal;
      await for (final event in provider.invoke(request)) {
        if (terminal != null) {
          reject('event-after-terminal', SiwcFailure.malformedResponse);
        }
        terminal = event.terminal;
        final output = event.output;
        final phase = output?.nativeMetadata?.data['phase'];
        if (output?.kind == ModelProviderOutputKind.text &&
            (output?.text?.trim().isNotEmpty ?? false) &&
            (phase == null || phase == 'final_answer')) {
          hasAnswer = true;
        }
      }
      if (_stopped.isCompleted) throw await _stopped.future;
      if (terminal?.settlement != ModelProviderSettlement.completed) {
        reject(
          terminal?.settlement.name ?? 'missing-terminal',
          siwcServiceFailure({'code': terminal?.failure?.providerCode}) ??
              (terminal?.failure == null
                  ? SiwcFailure.incomplete
                  : SiwcFailure.providerFailure),
        );
      }
      if (!hasAnswer) reject('no-completed-answer', SiwcFailure.incomplete);
      final effective = terminal!.effectiveModel;
      if (effective == null) {
        reject('model-not-reported', SiwcFailure.incomplete);
      }
      if (!initial.safeModelId(effective) || !current.safeModelId(effective)) {
        reject('invalid-model', SiwcFailure.malformedResponse);
      }
      if (auth.revision != published) {
        reject('revision-changed', SiwcFailure.incomplete);
      }
      report('completed service-reported=$effective');
    } finally {
      wake?.cancel();
      deadline?.cancel();
      _provider?.close();
      _provider = null;
      _catalog?.close();
      _catalog = null;
    }
  }
}
