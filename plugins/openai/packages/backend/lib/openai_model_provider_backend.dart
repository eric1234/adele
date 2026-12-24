import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:crypto/crypto.dart';
import 'package:openai_contract/openai_contract.dart'
    show openAiResponsesItemKind, openAiResponsesItemVersion;

import 'src/openai_api_key.dart';
import 'src/openai_endpoint.dart';
import 'src/openai_native_presentation.dart';
import 'src/openai_replay.dart';
import 'src/openai_request_continuity.dart';
import 'src/openai_sse.dart';
import 'src/siwc_auth.dart';
import 'src/siwc_http.dart';
import 'src/siwc_session.dart';

export 'src/openai_configured_provider.dart';
export 'src/openai_configured_refresh.dart';
export 'src/openai_model_catalog.dart';
export 'src/siwc_model_catalog.dart';

part 'src/siwc_responses.dart';

const String openAiPluginId = 'dev.adele.openai';
const String openAiApiKeyProviderId = 'dev.adele.openai.api-key';
const String _semanticMetadataKind = 'openai.responses.semantic-item.v1';
const int _maximumErrorBodyBytes = 16 * 1024;

// Exact maintained IDs with summary support in OpenAI's reasoning guide and
// first-party Codex catalog; explicit effort is lowered independently below.
// https://developers.openai.com/api/docs/guides/reasoning#reasoning-summaries
// https://github.com/openai/codex/blob/7f01a84effccef40d4726c3ca12e6c839ec98d7a/codex-rs/models-manager/models.json
const Set<String> _reasoningSummaryModels = <String>{
  'gpt-6-astra',
  'gpt-5.6-sol',
  'gpt-5.6-terra',
  'gpt-5.6-luna',
  'gpt-5.5',
  'gpt-5.4',
};

final class OpenAiModelProvider implements ModelProviderService {
  OpenAiModelProvider({
    required String apiKey,
    OpenAiApiKeyReplay? apiKeyReplay,
    OpenAiContinuity? continuity,
    Uri? endpoint,
    HttpClient? httpClient,
    this.responseOpenTimeout = const Duration(seconds: 30),
    this.inactivityTimeout = const Duration(minutes: 5),
    this.transportRetryDelay = const Duration(milliseconds: 200),
    this.cleanupTimeout = const Duration(seconds: 1),
  }) : _continuity = continuity ?? OpenAiContinuity(),
       _ownsContinuity = continuity == null,
       _apiKey = validateOpenAiApiKey(apiKey),
       _siwcAuth = null,
       _endpoint = validateOpenAiEndpoint(
         endpoint ?? Uri.parse(openAiDefaultResponsesEndpoint),
       ),
       _httpClient = httpClient ?? HttpClient(),
       _ownsHttpClient = httpClient == null {
    _apiKeyOwner = _endpoint.toString() == openAiDefaultResponsesEndpoint
        ? apiKeyReplay?.capture(_apiKey!) ?? OpenAiReplayOwner()
        : null;
  }

  /// The registration and authentication lifecycle are bound here. The caller
  /// owns their lifetime; closing this consumer does not sign anyone out.
  /// Unlike API-key routes, the official plan route has no endpoint setting.
  OpenAiModelProvider.siwc({
    required SiwcBindingSource authorization,
    HttpClient? httpClient,
    this.responseOpenTimeout = const Duration(seconds: 30),
    this.inactivityTimeout = const Duration(minutes: 5),
    this.transportRetryDelay = const Duration(milliseconds: 200),
    this.cleanupTimeout = const Duration(seconds: 1),
  }) : _continuity = OpenAiContinuity(),
       _ownsContinuity = true,
       _apiKey = null,
       _apiKeyOwner = null,
       _siwcAuth = authorization,
       _endpoint = Uri.parse('$siwcResource/responses'),
       _httpClient = httpClient ?? HttpClient(),
       _ownsHttpClient = httpClient == null;

  final String? _apiKey;
  final OpenAiContinuity _continuity;
  final bool _ownsContinuity;
  late final OpenAiReplayOwner? _apiKeyOwner;
  final SiwcBindingSource? _siwcAuth;
  // Each selected binding follows ordinary token rotations but never another
  // sign-in. Neither auth.revision nor the protected lifecycle is replay data.
  late final _siwcOwners = Expando<_SiwcOwner>();
  final Uri _endpoint;
  final HttpClient _httpClient;
  final bool _ownsHttpClient;
  final Duration responseOpenTimeout;
  final Duration inactivityTimeout;
  final Duration transportRetryDelay;
  final Duration cleanupTimeout;
  final Set<Future<void> Function()> _invocations = {};
  bool _closed = false;

  void close() {
    if (_closed) return;
    _closed = true;
    if (_ownsContinuity) _continuity.clear();
    for (final cancel in _invocations.toList()) {
      unawaited(cancel());
    }
    if (_ownsHttpClient) _httpClient.close();
  }

  @override
  Stream<ModelProviderEvent> invoke(ModelProviderRequest request) {
    late StreamController<ModelProviderEvent> controller;
    _OpenAiHttpAttempt? attempt;
    bool cancelled = false;
    bool settled = false;
    bool published = false;
    int httpAttempts = 0;
    int transportRetries = 0;
    late final OpenAiSubmission submission;
    late final _SiwcSessionId? sessionId;
    bool receivedTerminal = false;
    Timer? retryTimer;
    Completer<void>? retryWait;
    final List<String> sensitiveValues = <String>[
      ?_apiKey,
      _endpoint.toString(),
      if (_endpoint.hasQuery) _endpoint.query,
    ];

    Future<void> cancel() async {
      cancelled = true;
      retryTimer?.cancel();
      if (retryWait case final wait? when !wait.isCompleted) wait.complete();
      _invocations.remove(cancel);
      unawaited(controller.close());
      await attempt?.stop();
    }

    String? safeIdentifier(String? value) {
      if (value == null || sensitiveValues.any(value.contains)) return null;
      return sessionId?.reflectedIn(value) == true ? null : value;
    }

    void emitTerminal(ModelProviderTerminal terminal, {SiwcSession? siwc}) {
      if (cancelled || settled) return;
      settled = true;
      final ModelProviderFailure? failure = terminal.failure;
      controller.add(
        _terminalEvent(
          ModelProviderTerminal(
            replayScope: terminal.replayScope,
            settlement: terminal.settlement,
            incompleteReason: terminal.incompleteReason,
            failure: failure == null
                ? null
                : ModelProviderFailure(
                    kind: failure.kind,
                    providerCode: _redactProviderText(
                      failure.providerCode,
                      sensitiveValues,
                    ),
                    providerMessage: _redactProviderText(
                      failure.providerMessage,
                      sensitiveValues,
                    ),
                    providerDetails: <String, Object?>{
                      'transportStage': attempt?.stage ?? 'authorization',
                      'cause': 'provider_terminal',
                      ...failure.providerDetails,
                      'httpAttemptCount': httpAttempts,
                      'transportRetryCount': transportRetries,
                      'outputPublished': published,
                    },
                  ),
            providerStopReason: siwc != null
                ? _siwcStopReason(terminal.providerStopReason)
                : _redactProviderText(
                    terminal.providerStopReason,
                    sensitiveValues,
                  ),
            usage: terminal.usage,
            effectiveModel: siwc != null
                ? (siwc.safeModelId(terminal.effectiveModel)
                      ? safeIdentifier(terminal.effectiveModel)
                      : null)
                : _redactProviderText(terminal.effectiveModel, sensitiveValues),
            responseId: siwc != null
                ? safeIdentifier(_siwcIdentifier(terminal.responseId, siwc))
                : _redactProviderText(terminal.responseId, sensitiveValues),
            requestId: _redactProviderText(terminal.requestId, sensitiveValues),
            nativeState: null,
            affinityState: submission.finish(receivedTerminal),
          ),
        ),
      );
      unawaited(controller.close());
    }

    void fail(
      ModelProviderFailureKind kind,
      String code,
      String message, {
      Map<String, Object?> details = const <String, Object?>{},
      String? requestId,
    }) {
      emitTerminal(
        _failedTerminal(
          kind,
          code,
          message,
          details: details,
          requestId: requestId,
        ),
      );
    }

    Future<void> start() async {
      if (cancelled || _closed) return;
      late final String body;
      late final OpenAiReplayOwner? replayOwner;
      final Map<String, Object?> payload;
      void invalidRequest(Object error) {
        final validation = error is _OpenAiRequestException ? error : null;
        fail(
          validation?.kind ?? ModelProviderFailureKind.invalidRequest,
          validation?.code ?? 'invalid_request',
          validation?.message ?? 'The model request could not be encoded.',
          details: const {
            'transportStage': 'request_validation',
            'cause': 'invalid_request',
          },
        );
      }

      try {
        try {
          sensitiveValues.addAll(
            _endpoint.queryParametersAll.values.expand((values) => values),
          );
        } on FormatException {
          throw const _OpenAiRequestException(
            ModelProviderFailureKind.invalidRequest,
            'invalid_endpoint_query',
            'The OpenAI endpoint query is not valid UTF-8.',
          );
        }
        // Validate the ordinary request before any SIWC credential work.
        payload = _lowerRequest(request, siwc: _siwcAuth != null);
      } on Object catch (error) {
        invalidRequest(error);
        return;
      }
      SiwcAuthBinding? binding;
      Future<void> send(_OpenAiHttpAttempt current, SiwcSession? siwc) async {
        String? requestId;
        int? status;
        bool isSuccess(int status) => siwc != null
            ? status == HttpStatus.ok
            : status >= 200 && status < 300;
        void reject(
          ModelProviderFailureKind kind,
          String code,
          String message, {
          bool retryable = false,
          Map<String, Object?> details = const {},
        }) {
          current.finish(
            _failedTerminal(
              kind,
              code,
              message,
              details: {
                if (siwc != null && status != null) 'status': status,
                ...details,
              },
              requestId: requestId,
            ),
            retryable: retryable,
          );
        }

        void transportError(Object error) {
          if (!current.active) return;
          final String cause = switch (error) {
            SocketException() => 'socket',
            HttpException() => 'http',
            HandshakeException() => 'tls',
            TimeoutException() => 'timeout',
            _ => 'unknown',
          };
          final Map<String, Object?> details = {
            'cause': cause,
            if (error is SocketException && error.osError != null)
              'osErrorCode': error.osError!.errorCode,
          };
          // Once a status is known, a broken error body must not turn that
          // nonretryable rejection into a retryable transport failure.
          if (status != null && !isSuccess(status)) {
            final failure = siwc != null
                ? _siwcHttpFailure(
                    status,
                    const _BoundedBody('', true),
                    requestId,
                  )
                : _classifyHttpFailure(
                    status,
                    '',
                    requestId,
                    null,
                    true,
                    sensitiveValues,
                  );
            reject(
              failure.kind,
              failure.code,
              failure.message,
              details: {...failure.details, ...details},
            );
            return;
          }
          final String code = current.stage == 'sse'
              ? 'stream_transport'
              : switch (error) {
                  SocketException() => 'network_error',
                  HttpException() => 'http_transport',
                  HandshakeException() => 'tls_error',
                  TimeoutException() => 'response_open_timeout',
                  _ => 'transport_error',
                };
          reject(
            ModelProviderFailureKind.transport,
            code,
            current.stage == 'sse'
                ? 'The OpenAI response stream failed.'
                : switch (error) {
                    SocketException() =>
                      'The OpenAI request could not reach the provider.',
                    HandshakeException() => 'The OpenAI TLS connection failed.',
                    HttpException() => 'The OpenAI HTTP operation failed.',
                    TimeoutException() =>
                      'The OpenAI HTTP response did not open before the deadline.',
                    _ => 'The OpenAI transport failed.',
                  },
            retryable:
                error is SocketException ||
                error is HttpException ||
                error is TimeoutException,
            details: details,
          );
        }

        try {
          if (!current.active) return;
          current.timer = Timer(responseOpenTimeout, () {
            reject(
              ModelProviderFailureKind.transport,
              'response_open_timeout',
              'The OpenAI HTTP response did not open before the deadline.',
              retryable: true,
              details: const {'cause': 'timeout'},
            );
          });
          final HttpClientRequest outgoing = await _httpClient.postUrl(
            _endpoint,
          );
          // postUrl has no per-request cancellation handle until it completes.
          // A late acquisition is never allowed to submit headers or a body.
          if (!current.active) {
            outgoing.abort();
            return;
          }
          current.request = outgoing;
          current.stage = 'request_submission';
          if (siwc != null) {
            await binding!.validate(siwc);
            // Validation may outlive this invocation or its connection deadline.
            // stop() owns the acquired request and aborts it on either path.
            if (!current.active || cancelled || _closed) return;
          }
          // Redirects would escape both the captured endpoint and attempt budget.
          outgoing.followRedirects = false;
          final bearer = siwc == null ? _apiKey! : binding!.accessToken(siwc);
          outgoing.headers.contentType = ContentType.json;
          outgoing.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
          outgoing.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $bearer',
          );
          final header = sessionId?.value;
          if (header != null) outgoing.headers.set('session_id', header);
          outgoing.write(body);
          submission.submitted(
            profile: siwc != null
                ? OpenAiRequestProfile.siwc
                : _apiKeyOwner != null
                ? OpenAiRequestProfile.officialApiKey
                : OpenAiRequestProfile.customOrUnknown,
            sessionIdHeaderSent: header != null,
          );
          current.stage = 'response_headers';
          final HttpClientResponse response = await outgoing.close();
          if (!current.active) {
            await _containCleanup(() async {
              try {
                outgoing.abort();
              } finally {
                await response.listen((_) {}, onError: (Object _) {}).cancel();
              }
            }, cleanupTimeout);
            return;
          }
          current.response = response;
          current.timer?.cancel();
          status = response.statusCode;
          final headerId =
              _diagnosticHeader(response.headers, 'x-request-id') ??
              _diagnosticHeader(response.headers, 'x-oai-request-id');
          requestId = siwc != null
              ? safeIdentifier(_siwcIdentifier(headerId, siwc))
              : _redactProviderText(headerId, sensitiveValues);
          if (!isSuccess(response.statusCode)) {
            final _BoundedBodyCapture capture = _BoundedBodyCapture(response);
            current.stage = 'error_body';
            current.errorBody = capture;
            current.timer = Timer(responseOpenTimeout, () {
              transportError(TimeoutException(''));
            });
            final _BoundedBody bodyCapture = await capture.result;
            if (!current.active) return;
            final _HttpFailure failure = siwc != null
                ? _siwcHttpFailure(response.statusCode, bodyCapture, requestId)
                : _classifyHttpFailure(
                    response.statusCode,
                    bodyCapture.text,
                    requestId,
                    _redactProviderText(
                      _diagnosticHeader(
                        response.headers,
                        HttpHeaders.retryAfterHeader,
                      ),
                      sensitiveValues,
                    ),
                    bodyCapture.truncated,
                    sensitiveValues,
                  );
            current.finish(
              _failedTerminal(
                failure.kind,
                failure.code,
                failure.message,
                details: failure.details,
                requestId: requestId,
              ),
            );
            return;
          }
          var untypedWithoutRecord = false;
          if (siwc != null) {
            final type = siwcContentTypeClass(response.headers);
            untypedWithoutRecord = type == 'missing';
            if (type != 'missing' && type != 'text/event-stream') {
              reject(
                ModelProviderFailureKind.malformedResponse,
                'unexpected_content_type',
                'The SIWC response is not an event stream.',
                details: {'contentType': type},
              );
              return;
            }
          }
          final OpenAiSseRecordDecoder decoder = OpenAiSseRecordDecoder();
          final guard = siwc != null ? _SiwcOutputGuard(siwc, sessionId) : null;
          final _ResponsesNormalizer normalizer = _ResponsesNormalizer(
            siwc: siwc != null,
            replayOwner: replayOwner,
            request: request,
            requestId: requestId,
            observe: (response) =>
                submission.details(response, httpAttempts, transportRetries),
            emit: (ModelProviderEvent event) {
              if (!current.active || cancelled || settled) return;
              if (event.kind == ModelProviderEventKind.terminal) {
                receivedTerminal = true;
                current.finish(event.terminal!);
              } else {
                guard?.validate(event);
                published = true;
                controller.add(event);
              }
            },
          );
          current.stage = 'sse';
          void resetInactivity() {
            current.timer?.cancel();
            if (!current.active || controller.isPaused) return;
            current.timer = Timer(inactivityTimeout, () {
              reject(
                ModelProviderFailureKind.transport,
                'sse_inactivity',
                'The OpenAI response stream exceeded the inactivity deadline.',
                retryable: true,
                details: const {'cause': 'inactivity'},
              );
            });
          }

          current.resumeInactivity = resetInactivity;
          resetInactivity();
          current.lines = response
              .map((List<int> bytes) {
                // Count bytes before UTF-8/line/SSE framing, including keepalives
                // and partial records, rather than requiring semantic progress.
                resetInactivity();
                return bytes;
              })
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .listen(
                (String line) {
                  if (!current.active) return;
                  try {
                    for (final String data in decoder.addLine(line)) {
                      normalizer.addData(data);
                      untypedWithoutRecord = false;
                    }
                  } on _OpenAiResponseException catch (error) {
                    reject(
                      ModelProviderFailureKind.malformedResponse,
                      error.code,
                      siwc == null
                          ? error.message
                          : 'The SIWC response event was invalid.',
                      details: const {'cause': 'invalid_sse'},
                    );
                  } on Object {
                    reject(
                      ModelProviderFailureKind.malformedResponse,
                      'malformed_stream',
                      'The OpenAI response stream was malformed.',
                      details: const {'cause': 'invalid_sse'},
                    );
                  }
                },
                onError: (Object error, StackTrace stackTrace) {
                  if (!current.active) return;
                  if (error is FormatException) {
                    reject(
                      ModelProviderFailureKind.malformedResponse,
                      'invalid_utf8',
                      'The OpenAI response stream was not valid UTF-8.',
                      details: const {'cause': 'invalid_utf8'},
                    );
                  } else {
                    transportError(error);
                  }
                },
                onDone: () {
                  if (!current.active) return;
                  if (decoder.hasPendingData) {
                    reject(
                      ModelProviderFailureKind.malformedResponse,
                      'unterminated_sse_event',
                      'The OpenAI SSE stream ended within an event record.',
                      details: const {'cause': 'invalid_sse'},
                    );
                    return;
                  }
                  reject(
                    ModelProviderFailureKind.malformedResponse,
                    'missing_terminal',
                    'The OpenAI response ended before a semantic terminal.',
                    // Untyped HTML and other non-stream bodies are not
                    // evidence of an interrupted SSE transport.
                    retryable: !untypedWithoutRecord,
                    details: const {'cause': 'premature_eof'},
                  );
                },
              );
          if (controller.isPaused) current.lines!.pause();
        } on SiwcFailure catch (failure) {
          final error = _siwcAuthorizationFailure(failure);
          reject(
            error.kind,
            error.code,
            error.message,
            details: const {
              'transportStage': 'authorization',
              'cause': 'authentication',
            },
          );
        } on _OpenAiResponseException catch (error) {
          reject(
            ModelProviderFailureKind.malformedResponse,
            error.code,
            error.message,
            details: const {'cause': 'invalid_headers'},
          );
        } on Object catch (error) {
          transportError(error);
        }
      }

      try {
        final selected = _siwcAuth?.selectBinding();
        binding = selected is Future<SiwcAuthBinding>
            ? await selected
            : selected;
        while (!cancelled && !settled) {
          // A retry may need renewal. Keep this attempt's snapshot for its
          // submission check and reflection guards even if a peer rotates it.
          final siwc = binding == null ? null : await binding.acquire();
          if (cancelled || _closed) return;
          if (httpAttempts == 0) {
            // Freeze routing alongside the body. A retry may renew the bearer
            // but never reselects the binding or changes the submission.
            final owner = binding == null
                ? null
                : _siwcOwners[binding] ??= _SiwcOwner();
            sessionId = owner?.sessionId(request.affinity?.id, request.model);
            replayOwner = owner?.replay ?? _apiKeyOwner;
            try {
              final scope = replayOwner?.scope;
              if (scope != null && request.historicalReplay.isNotEmpty) {
                final inputs = _lowerInputs(
                  request,
                  siwc: siwc != null,
                  scope: scope,
                );
                payload['input'] = inputs;
                // Error messages, codes and diagnostic headers can reflect
                // rejected input. Never let the opaque payload escape in them.
                for (final item in inputs) {
                  if (item['encrypted_content'] case final String encrypted
                      when encrypted.isNotEmpty) {
                    sensitiveValues.add(encrypted);
                  }
                }
              }
              body = jsonEncode(payload);
            } on Object catch (error) {
              invalidRequest(error);
              return;
            }
            submission.capture(payload, body, replayOwner);
          }
          // A completed acquire may have queued this continuation just before
          // sign-out or another rotation. Do not open HTTP for a stale grant.
          if (siwc != null) binding!.accessToken(siwc);
          final current = _OpenAiHttpAttempt(cleanupTimeout);
          attempt = current;
          httpAttempts++;
          unawaited(send(current, siwc));
          final result = await current.result.future;
          if (result == null || cancelled) return;
          final retryTransport =
              result.retryable && !published && transportRetries == 0;
          // Terminal delivery does not wait on potentially slow transport cleanup.
          if (!retryTransport) {
            emitTerminal(result.terminal, siwc: siwc);
            await current.stop();
            return;
          }
          await current.stop();
          if (cancelled) return;
          transportRetries++;
          final wait = Completer<void>();
          retryWait = wait;
          retryTimer = Timer(transportRetryDelay, wait.complete);
          await wait.future;
        }
      } on SiwcFailure catch (failure) {
        final error = _siwcAuthorizationFailure(failure);
        fail(
          error.kind,
          error.code,
          error.message,
          details: const {
            'transportStage': 'authorization',
            'cause': 'authentication',
          },
        );
      } on Object {
        fail(
          ModelProviderFailureKind.transport,
          'transport_error',
          'The OpenAI transport failed.',
          details: const {'cause': 'unknown'},
        );
      }
    }

    controller = StreamController<ModelProviderEvent>(
      sync: true,
      onListen: () {
        submission = _continuity.begin(request.affinity);
        if (_closed) {
          fail(
            ModelProviderFailureKind.unavailable,
            'provider_closed',
            'The OpenAI provider is closed.',
          );
          return;
        }
        _invocations.add(cancel);
        // Let an immediate cancellation fence both authority and HTTP access.
        unawaited(Future<void>.microtask(start));
      },
      onPause: () {
        if (attempt?.stage == 'sse') attempt?.timer?.cancel();
        attempt?.lines?.pause();
      },
      onResume: () {
        attempt?.resumeInactivity?.call();
        attempt?.lines?.resume();
      },
      onCancel: cancel,
    );
    return controller.stream;
  }
}

// Each attempt owns its fence and resources. Completing it revokes callbacks
// synchronously, even if the platform cannot yet finish acquisition/cancellation.
final class _OpenAiHttpAttempt {
  _OpenAiHttpAttempt(this.cleanupTimeout);

  final Duration cleanupTimeout;
  final Completer<_OpenAiAttemptResult?> result = Completer();
  HttpClientRequest? request;
  HttpClientResponse? response;
  StreamSubscription<String>? lines;
  _BoundedBodyCapture? errorBody;
  Timer? timer;
  void Function()? resumeInactivity;
  String stage = 'connection';
  bool active = true;
  Future<void>? _stopping;

  void finish(ModelProviderTerminal terminal, {bool retryable = false}) {
    if (!active) return;
    active = false;
    timer?.cancel();
    result.complete(_OpenAiAttemptResult(terminal, retryable));
  }

  Future<void> stop() {
    if (_stopping case final existing?) return existing;
    active = false;
    timer?.cancel();
    if (!result.isCompleted) result.complete(null);
    return _stopping = Future<void>.microtask(
      () => _containCleanup(() async {
        try {
          request?.abort();
        } finally {
          await Future.wait<void>([
            if (lines != null) Future.sync(lines!.cancel),
            if (errorBody != null) Future.sync(errorBody!.cancel),
            if (lines == null && errorBody == null && response != null)
              Future.sync(
                () => response!.listen((_) {}, onError: (Object _) {}).cancel(),
              ),
          ]);
        }
      }, cleanupTimeout),
    );
  }
}

final class _OpenAiAttemptResult {
  const _OpenAiAttemptResult(this.terminal, this.retryable);
  final ModelProviderTerminal terminal;
  final bool retryable;
}

Future<void> _containCleanup(
  Future<void> Function() cleanup,
  Duration timeout,
) async {
  try {
    await Future<void>.sync(cleanup).timeout(timeout);
  } on Object {
    // The attempt is already fenced; late cleanup errors cannot change settlement
    // or escape. Never force-close a client shared by another invocation.
  }
}

Map<String, Object?> _lowerRequest(
  ModelProviderRequest request, {
  required bool siwc,
}) {
  if (request.providerOptions.isNotEmpty) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.unsupportedRequest,
      'unsupported_provider_options',
      'OpenAI provider options are not supported in this phase.',
    );
  }
  if (request.nativeState != null) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.unsupportedRequest,
      'unsupported_native_state',
      'Invocation-native continuation is not supported.',
    );
  }
  if (siwc && request.maxOutputTokens != null) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.unsupportedRequest,
      'siwc_max_output_tokens_unsupported',
      'Sign in with ChatGPT does not support an explicit output-token cap.',
    );
  }
  if (siwc &&
      (request.model == 'gpt-6.2-sol' || request.model == 'gpt-6.2-astra') &&
      request.reasoningEffort == ModelReasoningEffort.none) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.unsupportedRequest,
      'unsupported_reasoning_effort',
      'The selected model does not support the requested reasoning effort.',
    );
  }
  final Map<String, Object?> reasoning = <String, Object?>{
    // The reasoning guide demonstrates summaries for 6.2 Astra, not 6.2 Sol.
    // Effort and encrypted replay do not depend on summary availability.
    if (_reasoningSummaryModels.contains(request.model) ||
        (siwc && request.model == 'gpt-6.2-astra'))
      'summary': 'auto',
    if (request.reasoningEffort case final ModelReasoningEffort effort)
      'effort': switch (effort) {
        ModelReasoningEffort.none => 'none',
        ModelReasoningEffort.minimal => 'minimal',
        ModelReasoningEffort.low => 'low',
        ModelReasoningEffort.medium => 'medium',
        ModelReasoningEffort.high => 'high',
        ModelReasoningEffort.xhigh => 'xhigh',
        ModelReasoningEffort.max => 'max',
      },
  };
  final names = <String>{};
  final functions = <Map<String, Object?>>[];
  for (final tool in request.tools) {
    if (siwc &&
        (!_siwcFunctionName.hasMatch(tool.name) || !names.add(tool.name))) {
      throw const _OpenAiRequestException(
        ModelProviderFailureKind.invalidRequest,
        'invalid_function_name',
        'Namespaced functions require distinct unqualified function names.',
      );
    }
    functions.add({
      'type': 'function',
      'name': tool.name,
      'description': tool.description,
      'parameters': tool.argumentsSchema,
      // Responses otherwise attempts to normalize optional fields to required.
      'strict': false,
    });
  }
  return <String, Object?>{
    'model': request.model,
    if (!siwc) 'instructions': request.instructions,
    'input': _lowerInputs(request, siwc: siwc),
    'tools': siwc && functions.isNotEmpty
        ? [
            {
              'type': 'namespace',
              'name': _siwcNamespace,
              'description': 'Functions provided by ADELE.',
              'tools': functions,
            },
          ]
        : functions,
    'tool_choice': switch (request.toolChoice) {
      ModelProviderToolChoice.auto => 'auto',
      ModelProviderToolChoice.none => 'none',
    },
    // Permit multiple calls in one response, not concurrent host execution.
    'parallel_tool_calls': true,
    if (request.maxOutputTokens != null)
      'max_output_tokens': request.maxOutputTokens,
    if (reasoning.isNotEmpty) 'reasoning': reasoning,
    'include': <String>['reasoning.encrypted_content'],
    'store': false,
    'stream': true,
  };
}

const _siwcNamespace = 'adele';
final _siwcFunctionName = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

List<Map<String, Object?>> _lowerInputs(
  ModelProviderRequest request, {
  required bool siwc,
  String? scope,
}) {
  final inputs = scope == null
      ? request.input
      : request.inputWithReplay(
          (replay) =>
              replay.scope == scope &&
              replay.items.every(
                (item) => _supportedReplayItem(item, request.input, siwc: siwc),
              ),
        );
  return [
    // Starting with GPT-6.2, top-level instructions follow input. Keep
    // ADELE's reusable instructions before the history on every continuation.
    if (siwc && request.instructions.isNotEmpty)
      {'role': 'developer', 'content': request.instructions},
    for (final input in inputs) _lowerInput(input, siwc: siwc),
  ];
}

// Unknown formats, compaction and reasoning without a stateless payload are
// ineligible as a whole exchange. Corrupt data in a known format still fails
// validation; never catch a lowering failure and try a portable request.
bool _supportedReplayItem(
  ModelProviderReplayItem item,
  List<ModelProviderInput> portable, {
  required bool siwc,
}) {
  final envelope = item.nativeMetadata;
  if (item.independent) {
    if (!_nativeFormat(envelope!)) return false;
    final native = envelope.data['item'];
    if (native is Map<String, Object?> && native['type'] is String) {
      if (native['type'] != 'reasoning') return false;
      if (!_validNativeItem(native)) throw _malformedNativeItem;
      return native['encrypted_content'] != null;
    }
    throw _malformedNativeItem;
  }
  final call = portable[item.inputIndex].toolProposal != null;
  if (envelope == null) return !siwc || !call;
  if (!_semanticFormat(envelope, call ? 'function_call' : 'message')) {
    return false;
  }
  if (siwc &&
      call &&
      envelope.data['namespace'] is String &&
      envelope.data['namespace'] != _siwcNamespace) {
    return false;
  }
  return true;
}

bool _nativeFormat(ModelProviderNativeEnvelope envelope) =>
    envelope.kind == openAiResponsesItemKind &&
    envelope.compatibility['version'] == openAiResponsesItemVersion &&
    envelope.compatibility.length == 1;

bool _semanticFormat(ModelProviderNativeEnvelope envelope, String type) =>
    envelope.kind == _semanticMetadataKind &&
    envelope.compatibility['version'] == 1 &&
    envelope.compatibility['itemType'] == type &&
    envelope.compatibility.length == 2;

const _malformedNativeItem = _OpenAiRequestException(
  ModelProviderFailureKind.invalidRequest,
  'malformed_native_item',
  'The native item does not contain valid Responses replay data.',
);

Map<String, Object?> _lowerInput(
  ModelProviderInput input, {
  required bool siwc,
}) {
  switch (input.kind) {
    case ModelProviderInputKind.message:
      final ModelProviderMessage message = input.message!;
      final Map<String, Object?> item = <String, Object?>{
        'type': 'message',
        'role': message.role == ModelProviderMessageRole.user
            ? 'user'
            : 'assistant',
        'content': message.content
            .map(
              (ModelProviderContent content) => <String, Object?>{
                'type': message.role == ModelProviderMessageRole.user
                    ? 'input_text'
                    : 'output_text',
                'text': content.text,
                if (message.role == ModelProviderMessageRole.assistant)
                  'annotations': <Object?>[],
              },
            )
            .toList(growable: false),
      };
      if (message.role == ModelProviderMessageRole.assistant) {
        if (input.itemId != null) item['id'] = input.itemId;
        final Map<String, Object?> metadata = _semanticMetadata(
          input.nativeMetadata,
          expectedType: 'message',
        );
        if (metadata['phase'] case final String phase) item['phase'] = phase;
        item['status'] = 'completed';
      } else if (input.itemId != null || input.nativeMetadata != null) {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.invalidRequest,
          'invalid_user_metadata',
          'User input cannot carry OpenAI output-item metadata.',
        );
      }
      return item;
    case ModelProviderInputKind.toolProposal:
      final ModelProviderToolProposal proposal = input.toolProposal!;
      final Map<String, Object?> metadata = _semanticMetadata(
        input.nativeMetadata,
        expectedType: 'function_call',
      );
      if (siwc &&
          (!_siwcFunctionName.hasMatch(proposal.name) ||
              (input.nativeMetadata != null &&
                  metadata['namespace'] != _siwcNamespace))) {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.invalidRequest,
          'invalid_function_identity',
          'The historical function does not have an unambiguous ADELE identity.',
        );
      }
      final arguments = jsonEncode(proposal.arguments);
      final original = metadata['arguments'] as String?;
      if (original != null) {
        // Preserve provider JSON spelling without allowing metadata to override
        // the semantic proposal. A conflicting envelope is not replayable.
        try {
          if (jsonEncode(jsonDecode(original)) != arguments) {
            throw const FormatException();
          }
        } on FormatException {
          throw const _OpenAiRequestException(
            ModelProviderFailureKind.invalidRequest,
            'conflicting_function_arguments',
            'Historical function arguments conflict with their metadata.',
          );
        }
      }
      return <String, Object?>{
        'type': 'function_call',
        if (input.itemId != null) 'id': input.itemId,
        'call_id': proposal.callId,
        'name': proposal.name,
        'arguments': original ?? arguments,
        'status': 'completed',
        if (siwc)
          'namespace': _siwcNamespace
        else if (metadata['namespace'] case final String namespace)
          'namespace': namespace,
      };
    case ModelProviderInputKind.toolOutcome:
      if (input.itemId != null || input.nativeMetadata != null) {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.invalidRequest,
          'invalid_tool_output_metadata',
          'Tool outcomes cannot carry OpenAI output-item metadata.',
        );
      }
      return <String, Object?>{
        'type': 'function_call_output',
        'call_id': input.toolOutcome!.callId,
        'output': input.toolOutcome!.content,
      };
    case ModelProviderInputKind.nativeItem:
      final ModelProviderNativeEnvelope envelope = input.nativeMetadata!;
      if (!_nativeFormat(envelope) ||
          envelope.data['item'] is! Map<String, Object?> ||
          envelope.data.length != 1) {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.invalidRequest,
          'incompatible_native_item',
          'The OpenAI native item envelope is incompatible.',
        );
      }
      final Map<String, Object?> item = Map<String, Object?>.from(
        envelope.data['item']! as Map<String, Object?>,
      );
      final Object? itemType = item['type'];
      if (itemType != 'reasoning' && itemType != 'compaction') {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.unsupportedRequest,
          'unsupported_native_item',
          'The OpenAI native item type is not safe for replay.',
        );
      }
      if (input.itemId != null && item['id'] != input.itemId) {
        throw const _OpenAiRequestException(
          ModelProviderFailureKind.invalidRequest,
          'conflicting_native_item_id',
          'The native item ID conflicts with its envelope.',
        );
      }
      if (siwc && !_validNativeItem(item)) throw _malformedNativeItem;
      return item;
  }
}

Map<String, Object?> _semanticMetadata(
  ModelProviderNativeEnvelope? envelope, {
  required String expectedType,
}) {
  if (envelope == null) return const <String, Object?>{};
  if (!_semanticFormat(envelope, expectedType)) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.invalidRequest,
      'incompatible_item_metadata',
      'The OpenAI semantic-item metadata is incompatible.',
    );
  }
  final allowed = expectedType == 'message'
      ? const {'phase'}
      : const {'namespace', 'arguments'};
  if (envelope.data.keys.any((String key) => !allowed.contains(key)) ||
      envelope.data.values.any((Object? value) => value is! String)) {
    throw const _OpenAiRequestException(
      ModelProviderFailureKind.invalidRequest,
      'malformed_item_metadata',
      'The OpenAI semantic-item metadata is malformed.',
    );
  }
  return envelope.data;
}

// Validate replay-bearing fields, not the optional display projection. Unknown
// provider fields and the encrypted value itself remain opaque and unchanged.
bool _validNativeItem(Map<String, Object?> item) {
  final id = item['id'];
  final encrypted = item['encrypted_content'];
  if (item['status'] != null && item['status'] != 'completed') return false;
  if (id != null && (id is! String || id.trim().isEmpty)) return false;
  if (encrypted != null && (encrypted is! String || encrypted.isEmpty)) {
    return false;
  }
  return item['type'] == 'reasoning' ? id != null : encrypted != null;
}

// Core already requires identical selected models. The service may report the
// dated snapshot behind an alias; other substitutions are not evidence of a
// compatible family, even if one model name is a prefix of the other.
bool _compatibleModel(String selected, Object? reported) {
  if (reported == null || reported == selected) return true;
  if (reported is! String || !reported.startsWith('$selected-')) return false;
  final date = reported.substring(selected.length + 1);
  return RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) &&
      DateTime.tryParse(date)?.toIso8601String().startsWith(date) == true;
}

final class _ResponsesNormalizer {
  _ResponsesNormalizer({
    required this.siwc,
    required this.replayOwner,
    required ModelProviderRequest request,
    required this.requestId,
    required this.observe,
    required this.emit,
  }) : selectedModel = request.model,
       callableNames =
           siwc && request.toolChoice == ModelProviderToolChoice.auto
           ? {for (final tool in request.tools) tool.name}
           : const {};

  final bool siwc;
  final String selectedModel;
  final OpenAiReplayOwner? replayOwner;
  bool _sawOutput = false;
  bool _replayable = true;
  final Set<String> callableNames;
  final String? requestId;
  final Map<String, Object?> Function(Map<String, Object?>) observe;
  final void Function(ModelProviderEvent) emit;
  bool settled = false;
  bool sawRefusal = false;
  final _callIds = <String>{};
  // Correlate optional terminal output without retaining a second copy of the
  // stream's potentially large (including encrypted) completed output items.
  final _items = <(String, String?, String?)>[];
  bool _sawPartialItem = false;

  void addData(String data) {
    if (settled) return;
    if (data == '[DONE]') {
      throw const _OpenAiResponseException(
        'unexpected_done_sentinel',
        'The OpenAI stream used a framing sentinel without a semantic terminal.',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(data);
    } on FormatException {
      throw const _OpenAiResponseException(
        'malformed_json',
        'An OpenAI SSE event did not contain valid JSON.',
      );
    }
    if (decoded is! Map<String, Object?> || decoded['type'] is! String) {
      throw const _OpenAiResponseException(
        'invalid_event',
        'An OpenAI SSE event has an invalid shape.',
      );
    }
    final String type = decoded['type']! as String;
    final Object? metadata = decoded['metadata'];
    // Status notifications are separate from the underlying event. Validate
    // both locations without treating either as output, routing, or retry authority.
    for (final Object? safety in <Object?>[
      decoded['safety_buffering'],
      if (type == 'response.metadata' &&
          metadata is Map<String, Object?> &&
          metadata['type'] == 'safety_buffering')
        metadata,
    ]) {
      if (safety == null || safety == false) continue;
      if (safety is! Map<String, Object?> ||
          safety['use_cases'] is! List<Object?> ||
          !(safety['use_cases']! as List<Object?>).every(
            (value) => value is String,
          ) ||
          safety['reasons'] is! List<Object?> ||
          !(safety['reasons']! as List<Object?>).every(
            (value) => value is String,
          ) ||
          (safety['retry_model'] != null && safety['retry_model'] is! String)) {
        throw const _OpenAiResponseException(
          'invalid_safety_metadata',
          'OpenAI safety-buffering metadata has an invalid shape.',
        );
      }
    }
    switch (type) {
      case 'response.metadata':
        if (metadata != null && metadata is! Map<String, Object?>) {
          throw const _OpenAiResponseException(
            'invalid_response_metadata',
            'OpenAI response metadata has an invalid shape.',
          );
        }
        if (metadata is Map<String, Object?> &&
            metadata.containsKey('type') &&
            metadata['type'] != 'safety_buffering') {
          throw const _OpenAiResponseException(
            'unsupported_response_metadata',
            'Typed OpenAI response metadata is not supported.',
          );
        }
        // Informational sideband is neither output nor terminal/affinity state.
        return;
      case 'keepalive':
      case 'response.created':
      case 'response.in_progress':
      case 'response.output_item.added':
      case 'response.content_part.added':
      case 'response.content_part.done':
      case 'response.output_text.done':
      case 'response.refusal.delta':
      case 'response.refusal.done':
      case 'response.function_call_arguments.delta':
      case 'response.function_call_arguments.done':
        return;
      case 'response.output_text.delta':
        final String delta = _requiredString(decoded, 'delta');
        if (delta.isEmpty) {
          throw const _OpenAiResponseException(
            'empty_text_delta',
            'An OpenAI text delta was empty.',
          );
        }
        emit(
          ModelProviderEvent(
            kind: ModelProviderEventKind.observation,
            observation: ModelProviderObservation(
              kind: ModelProviderObservationKind.textDelta,
              textDelta: delta,
              itemId: _optionalString(decoded['item_id']),
            ),
            output: null,
            terminal: null,
          ),
        );
        return;
      case 'response.output_item.done':
        _outputItem(_requiredMap(decoded, 'item'));
        return;
      case 'response.completed':
      case 'response.incomplete':
      case 'response.failed':
        final response = _requiredMap(decoded, 'response');
        if (siwc &&
            response.containsKey('status') &&
            'response.${response['status']}' != type) {
          throw const _OpenAiResponseException(
            'conflicting_response_status',
            'The OpenAI terminal status conflicts with its event.',
          );
        }
        switch (type) {
          case 'response.completed':
            _settleCompleted(response);
          case 'response.incomplete':
            _settleIncomplete(response);
          case 'response.failed':
            _settleFailed(response);
        }
        return;
      case 'error':
        _settleError(decoded);
        return;
      default:
        if (type.startsWith('response.') &&
            (type.endsWith('.delta') ||
                type.endsWith('.added') ||
                type.endsWith('.done'))) {
          return;
        }
        throw _OpenAiResponseException(
          'unsupported_event',
          'Unsupported authoritative OpenAI event: $type.',
        );
    }
  }

  void _outputItem(Map<String, Object?> item) {
    final String type = _requiredString(item, 'type');
    final String? id = _optionalString(item['id']);
    if (siwc) {
      if (item['status'] == 'incomplete') {
        // A response.incomplete may close a partial message or function call.
        // Its arguments are not a proposal, even if they happen to parse.
        _sawPartialItem = true;
        return;
      }
      if (item['status'] != null && item['status'] != 'completed') {
        throw const _OpenAiResponseException(
          'invalid_item_status',
          'An OpenAI completed item has invalid status.',
        );
      }
      if (item['id'] != null && (id == null || id.trim().isEmpty)) {
        throw const _OpenAiResponseException(
          'invalid_item_id',
          'An OpenAI completed item has an invalid ID.',
        );
      }
      _items.add((
        type,
        id,
        type == 'function_call' ? _optionalString(item['call_id']) : null,
      ));
    }
    _sawOutput = true;
    if ((item['status'] != null && item['status'] != 'completed') ||
        (item['id'] != null && (id == null || id.trim().isEmpty))) {
      _replayable = false;
    }
    switch (type) {
      case 'message':
        if (item['role'] != 'assistant' || item['content'] is! List<Object?>) {
          throw const _OpenAiResponseException(
            'invalid_message',
            'A completed OpenAI message has an invalid shape.',
          );
        }
        final List<Object?> content = item['content']! as List<Object?>;
        final StringBuffer text = StringBuffer();
        final StringBuffer refusal = StringBuffer();
        for (final Object? part in content) {
          if (part is! Map<String, Object?> || part['type'] is! String) {
            throw const _OpenAiResponseException(
              'invalid_message_content',
              'A completed OpenAI message contains invalid content.',
            );
          }
          switch (part['type']) {
            case 'output_text':
              final Object? annotations = part['annotations'];
              if (annotations is! List<Object?>) {
                throw const _OpenAiResponseException(
                  'invalid_output_text_annotations',
                  'OpenAI output text annotations were missing or malformed.',
                );
              }
              if (annotations.isNotEmpty) {
                throw const _OpenAiResponseException(
                  'unsupported_output_text_annotations',
                  'OpenAI output text annotations are not supported in B4.',
                );
              }
              text.write(_requiredString(part, 'text'));
            case 'refusal':
              refusal.write(_requiredString(part, 'refusal'));
            default:
              throw const _OpenAiResponseException(
                'unsupported_message_content',
                'A completed OpenAI message contains unsupported content.',
              );
          }
        }
        if (text.isNotEmpty && refusal.isNotEmpty) {
          throw const _OpenAiResponseException(
            'mixed_refusal',
            'A completed OpenAI message mixed text and refusal content.',
          );
        }
        final String output = refusal.isNotEmpty
            ? refusal.toString()
            : text.toString();
        if (output.isEmpty) {
          throw const _OpenAiResponseException(
            'empty_message',
            'A completed OpenAI message had no output.',
          );
        }
        sawRefusal = sawRefusal || refusal.isNotEmpty;
        final String? phase = _optionalString(item['phase']);
        emit(
          _outputEvent(
            ModelProviderOutput(
              kind: ModelProviderOutputKind.text,
              text: output,
              toolProposal: null,
              itemId: id,
              nativeMetadata: phase == null
                  ? null
                  : ModelProviderNativeEnvelope(
                      kind: _semanticMetadataKind,
                      compatibility: const <String, Object?>{
                        'version': 1,
                        'itemType': 'message',
                      },
                      data: <String, Object?>{'phase': phase},
                    ),
              nativePresentation: null,
            ),
          ),
        );
        return;
      case 'function_call':
        final String callId = _requiredNonEmptyString(item, 'call_id');
        final String name = _requiredNonEmptyString(item, 'name');
        if (siwc &&
            (item['namespace'] != _siwcNamespace ||
                !callableNames.contains(name))) {
          throw const _OpenAiResponseException(
            'unexpected_function_identity',
            'The returned function is not a callable member of the ADELE namespace.',
          );
        }
        if (siwc && !_callIds.add(callId)) {
          throw const _OpenAiResponseException(
            'duplicate_call_id',
            'OpenAI reused a function call ID within one response.',
          );
        }
        final caller = item['caller'];
        if (siwc &&
            ((item['async'] != null && item['async'] != false) ||
                (caller != null &&
                    (caller is! Map<String, Object?> ||
                        caller['type'] != 'direct')))) {
          throw const _OpenAiResponseException(
            'unsupported_function_context',
            'OpenAI emitted an unsupported function execution context.',
          );
        }
        final String encodedArguments = _requiredString(item, 'arguments');
        final Object? arguments;
        try {
          arguments = jsonDecode(encodedArguments);
        } on FormatException {
          throw const _OpenAiResponseException(
            'malformed_function_arguments',
            'OpenAI function arguments were not valid JSON.',
          );
        }
        if (arguments is! Map<String, Object?>) {
          throw const _OpenAiResponseException(
            'non_object_function_arguments',
            'OpenAI function arguments were not a JSON object.',
          );
        }
        final String? namespace = _optionalString(item['namespace']);
        final preserveArguments = jsonEncode(arguments) != encodedArguments;
        emit(
          _outputEvent(
            ModelProviderOutput(
              kind: ModelProviderOutputKind.toolProposal,
              text: null,
              toolProposal: ModelProviderToolProposal(
                callId: callId,
                name: name,
                arguments: arguments,
              ),
              itemId: id,
              nativeMetadata: namespace == null && !preserveArguments
                  ? null
                  : ModelProviderNativeEnvelope(
                      kind: _semanticMetadataKind,
                      compatibility: const <String, Object?>{
                        'version': 1,
                        'itemType': 'function_call',
                      },
                      data: <String, Object?>{
                        'namespace': ?namespace,
                        if (preserveArguments) 'arguments': encodedArguments,
                      },
                    ),
              nativePresentation: null,
            ),
          ),
        );
        return;
      case 'reasoning':
      case 'compaction':
        final valid = _validNativeItem(item);
        if (siwc && !valid) {
          throw const _OpenAiResponseException(
            'malformed_native_item',
            'OpenAI returned malformed native replay data.',
          );
        }
        if (type == 'compaction' ||
            !valid ||
            item['encrypted_content'] == null) {
          _replayable = false;
        }
        final ModelProviderNativeEnvelope nativeMetadata =
            ModelProviderNativeEnvelope(
              kind: openAiResponsesItemKind,
              compatibility: const <String, Object?>{
                'version': openAiResponsesItemVersion,
              },
              data: <String, Object?>{'item': item},
            );
        emit(
          _outputEvent(
            ModelProviderOutput(
              kind: ModelProviderOutputKind.nativeItem,
              text: null,
              toolProposal: null,
              itemId: id,
              nativeMetadata: nativeMetadata,
              nativePresentation: projectOpenAiReasoningSummary(nativeMetadata),
            ),
          ),
        );
        return;
      case 'web_search_call':
      case 'file_search_call':
      case 'computer_call':
      case 'code_interpreter_call':
      case 'custom_tool_call':
      case 'mcp_call':
        throw _OpenAiResponseException(
          'provider_hosted_tool_output',
          'OpenAI emitted unsupported provider-hosted tool output: $type.',
        );
      default:
        throw _OpenAiResponseException(
          'unsupported_output_item',
          'OpenAI emitted an unsupported completed output item: $type.',
        );
    }
  }

  void _settleCompleted(Map<String, Object?> response) {
    if (siwc) {
      if (_items.isEmpty ||
          _sawPartialItem ||
          response['error'] != null ||
          response['incomplete_details'] != null) {
        throw const _OpenAiResponseException(
          'invalid_completion',
          'OpenAI did not complete the response with authoritative output.',
        );
      }
      if (response.containsKey('output')) {
        final output = response['output'];
        if (output is! List<Object?> || output.length != _items.length) {
          throw const _OpenAiResponseException(
            'conflicting_terminal_output',
            'The terminal output conflicts with completed OpenAI items.',
          );
        }
        for (var i = 0; i < output.length; i++) {
          final item = output[i];
          if (item is! Map<String, Object?> ||
              (
                    item['type'],
                    item['id'],
                    item['type'] == 'function_call' ? item['call_id'] : null,
                  ) !=
                  _items[i] ||
              (item['status'] != null && item['status'] != 'completed')) {
            throw const _OpenAiResponseException(
              'conflicting_terminal_output',
              'The terminal output conflicts with completed OpenAI items.',
            );
          }
        }
      }
    }
    final ModelProviderTerminal metadata = _terminalMetadata(response);
    settled = true;
    emit(
      _terminalEvent(
        ModelProviderTerminal(
          replayScope:
              !sawRefusal &&
                  _replayable &&
                  _sawOutput &&
                  (response['status'] == null ||
                      response['status'] == 'completed') &&
                  response['error'] == null &&
                  response['incomplete_details'] == null &&
                  _compatibleModel(selectedModel, response['model'])
              ? replayOwner?.issue()
              : null,
          settlement: sawRefusal
              ? ModelProviderSettlement.refused
              : ModelProviderSettlement.completed,
          incompleteReason: null,
          failure: null,
          providerStopReason: sawRefusal ? 'refusal' : 'completed',
          usage: metadata.usage,
          effectiveModel: metadata.effectiveModel,
          responseId: metadata.responseId,
          requestId: metadata.requestId,
          nativeState: null,
          affinityState: null,
        ),
      ),
    );
  }

  void _settleIncomplete(Map<String, Object?> response) {
    final ModelProviderTerminal metadata = _terminalMetadata(response);
    final Map<String, Object?>? details =
        response['incomplete_details'] as Map<String, Object?>?;
    final String reason = _optionalString(details?['reason']) ?? 'unknown';
    settled = true;
    emit(
      _terminalEvent(
        ModelProviderTerminal(
          replayScope: null,
          settlement: ModelProviderSettlement.incomplete,
          incompleteReason: reason == 'max_output_tokens'
              ? ModelProviderIncompleteReason.outputLimit
              : ModelProviderIncompleteReason.other,
          failure: null,
          providerStopReason: reason,
          usage: metadata.usage,
          effectiveModel: metadata.effectiveModel,
          responseId: metadata.responseId,
          requestId: metadata.requestId,
          nativeState: null,
          affinityState: null,
        ),
      ),
    );
  }

  void _settleFailed(Map<String, Object?> response) {
    final ModelProviderTerminal metadata = _terminalMetadata(response);
    final Map<String, Object?> error = response['error'] is Map<String, Object?>
        ? response['error']! as Map<String, Object?>
        : const <String, Object?>{};
    settled = true;
    emit(
      _terminalEvent(
        ModelProviderTerminal(
          replayScope: null,
          settlement: ModelProviderSettlement.failed,
          incompleteReason: null,
          failure: siwc
              ? _siwcServiceError(error)
              : ModelProviderFailure(
                  kind: ModelProviderFailureKind.providerFailure,
                  providerCode: _optionalString(error['code']),
                  providerMessage:
                      _optionalString(error['message']) ??
                      'OpenAI generation failed.',
                  providerDetails: const <String, Object?>{},
                ),
          providerStopReason: 'failed',
          usage: metadata.usage,
          effectiveModel: metadata.effectiveModel,
          responseId: metadata.responseId,
          requestId: metadata.requestId,
          nativeState: null,
          affinityState: null,
        ),
      ),
    );
  }

  void _settleError(Map<String, Object?> event) {
    final Map<String, Object?> error = event['error'] is Map<String, Object?>
        ? event['error']! as Map<String, Object?>
        : event;
    if (siwc) {
      // The same fixed failure mapping handles response.failed and error events.
      _settleFailed({'error': error});
      return;
    }
    settled = true;
    emit(
      _terminalEvent(
        _failedTerminal(
          ModelProviderFailureKind.providerFailure,
          _optionalString(error['code']) ??
              _optionalString(error['type']) ??
              'provider_error',
          _optionalString(error['message']) ?? 'OpenAI reported an error.',
          requestId: requestId,
        ),
      ),
    );
  }

  ModelProviderTerminal _terminalMetadata(Map<String, Object?> response) {
    final Map<String, Object?>? usage =
        response['usage'] as Map<String, Object?>?;
    final Map<String, Object?>? inputDetails =
        usage?['input_tokens_details'] as Map<String, Object?>?;
    final Map<String, Object?>? outputDetails =
        usage?['output_tokens_details'] as Map<String, Object?>?;
    return ModelProviderTerminal(
      replayScope: null,
      settlement: ModelProviderSettlement.completed,
      incompleteReason: null,
      failure: null,
      providerStopReason: null,
      usage: usage == null
          ? null
          : ModelProviderUsage(
              inputTokens: _optionalInt(usage['input_tokens']),
              outputTokens: _optionalInt(usage['output_tokens']),
              cacheReadTokens: _optionalInt(inputDetails?['cached_tokens']),
              cacheWriteTokens: _optionalInt(
                inputDetails?['cache_write_tokens'],
              ),
              providerDetails: <String, Object?>{
                if (_optionalInt(usage['total_tokens']) case final int value)
                  'totalTokens': value,
                if (_optionalInt(outputDetails?['reasoning_tokens'])
                    case final int value)
                  'reasoningTokens': value,
                ...observe(response),
              },
            ),
      effectiveModel: _optionalNonBlankString(response['model']),
      responseId: _optionalString(response['id']),
      requestId: requestId,
      nativeState: null,
      affinityState: null,
    );
  }
}

final class _BoundedBodyCapture {
  _BoundedBodyCapture(HttpClientResponse response) {
    _subscription = response.listen(
      _add,
      onError: _fail,
      onDone: _finishNaturally,
    );
  }

  final BytesBuilder _bytes = BytesBuilder(copy: false);
  final Completer<_BoundedBody> _result = Completer<_BoundedBody>();
  late final StreamSubscription<List<int>> _subscription;
  Future<void>? _cancellation;

  Future<_BoundedBody> get result => _result.future;

  void _add(List<int> chunk) {
    if (_result.isCompleted) return;
    final int remaining = _maximumErrorBodyBytes - _bytes.length;
    if (chunk.length >= remaining) {
      if (remaining > 0) {
        _bytes.add(chunk.take(remaining).toList(growable: false));
      }
      _result.complete(_captured(truncated: true));
      return;
    }
    _bytes.add(chunk);
  }

  void _finishNaturally() {
    if (!_result.isCompleted) {
      _result.complete(_captured(truncated: false));
    }
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (!_result.isCompleted) _result.completeError(error, stackTrace);
  }

  Future<void> cancel() {
    final Future<void>? existing = _cancellation;
    if (existing != null) return existing;
    if (!_result.isCompleted) _result.complete(_captured(truncated: true));
    final Future<void> operation = _subscription.cancel();
    _cancellation = operation;
    return operation;
  }

  _BoundedBody _captured({required bool truncated}) => _BoundedBody(
    utf8.decode(_bytes.takeBytes(), allowMalformed: true),
    truncated,
  );
}

_HttpFailure _classifyHttpFailure(
  int status,
  String body,
  String? requestId,
  String? retryAfter,
  bool truncated,
  List<String> sensitiveValues,
) {
  String? code;
  String? message;
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is Map<String, Object?> &&
        decoded['error'] is Map<String, Object?>) {
      final Map<String, Object?> error =
          decoded['error']! as Map<String, Object?>;
      code =
          _optionalNonBlankString(error['code']) ??
          _optionalNonBlankString(error['type']);
      message = _optionalNonBlankString(error['message']);
    } else if (decoded is Map<String, Object?>) {
      code = _optionalNonBlankString(decoded['code']);
      message =
          _optionalNonBlankString(decoded['detail']) ??
          _optionalNonBlankString(decoded['message']);
    }
  } on FormatException {
    // The bounded raw body is deliberately not retained in diagnostics.
  }
  code = _redactProviderText(code, sensitiveValues);
  message = _redactProviderText(message, sensitiveValues);
  final ModelProviderFailureKind kind = switch (status) {
    400 => ModelProviderFailureKind.invalidRequest,
    401 => ModelProviderFailureKind.authentication,
    403 => ModelProviderFailureKind.permission,
    404 => ModelProviderFailureKind.unsupportedRequest,
    429 => ModelProviderFailureKind.rateLimited,
    >= 500 => ModelProviderFailureKind.unavailable,
    _ => ModelProviderFailureKind.providerFailure,
  };
  return _HttpFailure(
    kind,
    code ?? 'http_$status',
    message ?? 'OpenAI rejected the request with HTTP $status.',
    <String, Object?>{
      'status': status,
      'requestId': ?requestId,
      'retryAfter': ?retryAfter,
      if (truncated) 'responseBodyTruncated': true,
    },
  );
}

ModelProviderEvent _outputEvent(ModelProviderOutput output) =>
    ModelProviderEvent(
      kind: ModelProviderEventKind.output,
      observation: null,
      output: output,
      terminal: null,
    );

ModelProviderEvent _terminalEvent(ModelProviderTerminal terminal) =>
    ModelProviderEvent(
      kind: ModelProviderEventKind.terminal,
      observation: null,
      output: null,
      terminal: terminal,
    );

ModelProviderTerminal _failedTerminal(
  ModelProviderFailureKind kind,
  String code,
  String message, {
  Map<String, Object?> details = const <String, Object?>{},
  String? requestId,
}) => ModelProviderTerminal(
  replayScope: null,
  settlement: ModelProviderSettlement.failed,
  incompleteReason: null,
  failure: ModelProviderFailure(
    kind: kind,
    providerCode: code,
    providerMessage: message,
    providerDetails: details,
  ),
  providerStopReason: 'failed',
  usage: null,
  effectiveModel: null,
  responseId: null,
  requestId: requestId,
  nativeState: null,
  affinityState: null,
);

Map<String, Object?> _requiredMap(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is Map<String, Object?>) return value;
  throw _OpenAiResponseException(
    'missing_$key',
    'The OpenAI event is missing required $key data.',
  );
}

String _requiredString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is String) return value;
  throw _OpenAiResponseException(
    'missing_$key',
    'The OpenAI event is missing required $key text.',
  );
}

String _requiredNonEmptyString(Map<String, Object?> map, String key) {
  final String value = _requiredString(map, key);
  if (value.trim().isNotEmpty) return value;
  throw _OpenAiResponseException(
    'empty_$key',
    'The OpenAI event contains empty required $key text.',
  );
}

String? _optionalString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

String? _optionalNonBlankString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value : null;

String? _diagnosticHeader(HttpHeaders headers, String name) {
  try {
    return _optionalNonBlankString(headers.value(name));
  } on HttpException {
    throw const _OpenAiResponseException(
      'invalid_response_headers',
      'The OpenAI response has ambiguous diagnostic headers.',
    );
  }
}

String? _redactProviderText(String? value, List<String> sensitiveValues) {
  if (value == null) return null;
  // Redacting a substring first would prevent matching the complete secret.
  final List<String> secrets =
      sensitiveValues
          .where((String sensitive) => sensitive.isNotEmpty)
          .toSet()
          .toList()
        ..sort(
          (String left, String right) => right.length.compareTo(left.length),
        );
  String redacted = value;
  for (final String sensitive in secrets) {
    redacted = redacted.replaceAll(sensitive, '[REDACTED]');
  }
  // Bound diagnostics only, after redaction so a boundary cannot expose part of
  // a secret. Semantic text and native output never pass through this function.
  return redacted.length <= 4096 ? redacted : redacted.substring(0, 4096);
}

int? _optionalInt(Object? value) => value is int && value >= 0 ? value : null;

final class _OpenAiRequestException implements Exception {
  const _OpenAiRequestException(this.kind, this.code, this.message);

  final ModelProviderFailureKind kind;
  final String code;
  final String message;
}

final class _OpenAiResponseException implements Exception {
  const _OpenAiResponseException(this.code, this.message);

  final String code;
  final String message;
}

final class _BoundedBody {
  const _BoundedBody(this.text, this.truncated);

  final String text;
  final bool truncated;
}

final class _HttpFailure {
  const _HttpFailure(this.kind, this.code, this.message, this.details);

  final ModelProviderFailureKind kind;
  final String code;
  final String message;
  final Map<String, Object?> details;
}
