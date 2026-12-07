import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_plugin_backend_support/adele_backend_credentials.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart'
    show AdeleHostRequestMultiplexer;
import 'package:adele_plugin_backend_support/backend_local_state.dart';
import 'package:openai_model_provider_backend/src/openai_chatgpt_auth.dart';
import 'package:openai_model_provider_backend/src/openai_configured_siwc.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';

// Deliberately not a stock backend. No services are advertised; only fixed
// evidence labels cross its controller port. OAuth still uses the real loopback
// callback, token verifier and SIWC HTTP operations, redirected to a test peer.
Future<void> main(List<String> arguments, Object? bootstrapMessage) async {
  final bootstrap = bootstrapMessage! as Map;
  final responses = bootstrap['responsePort'] as SendPort;
  final requests = AdeleHostRequestMultiplexer(send: responses.send);
  final context = bootstrap['hostInfrastructureContext'] as String;
  final client = AdeleCredentialClient(
    hostRequests: requests,
    hostInfrastructureContext: context,
  );
  final localState = BackendLocalStateServiceClient(
    requests.bindInfrastructure(
      hostInfrastructureContext: context,
      serviceId: backendLocalStateServiceId,
    ),
  );
  final commands = ReceivePort();
  final fixture = _Fixture(client, localState);
  final startup = client.takeStartupManagedCapture(bootstrap);
  (bootstrap['bootstrapPort'] as SendPort).send({
    'kind': 'ready',
    'commandPort': commands.sendPort,
    'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
  });
  // These explicit fixture controls select their own fresh captures. Release
  // the unused bootstrap ownership once the receive loop can answer it.
  if (startup != null) unawaited(startup.release());
  try {
    await for (final message in commands) {
      if (requests.handleResponse(message)) continue;
      if (message is! Map || message['kind'] != 'request') continue;
      void reply(Object value) => responses.send({
        'kind': 'response',
        'requestId': message['requestId'],
        'ok': true,
        'payload': {'result': value},
      });
      if (message['method'] == 'shutdown') {
        // Abrupt generation loss is intentional in one test. Other callers
        // can explicitly retire the owner while its infrastructure is live.
        reply('stopped');
        break;
      }
      unawaited(() async {
        try {
          reply(
            await fixture.run(
              message['method'] as String,
              message['payload'] as Map,
            ),
          );
        } on SiwcFailure catch (failure) {
          reply(failure.name);
        } on ModelCatalogFailure catch (failure) {
          reply(failure.code);
        } on Object {
          reply('fixtureFailure');
        }
      }());
    }
  } finally {
    commands.close();
    requests.close();
    // Normal retirement is exercised explicitly while the generation is live.
    // Host shutdown can also intentionally cut off a pending remote exchange.
    for (final instance in fixture.configured.values) {
      try {
        await instance.close();
      } on Object {
        // No reverse authority remains after generation shutdown.
      }
    }
  }
}

final class _Fixture {
  _Fixture(this.client, this.localState);
  final AdeleCredentialClient client;
  final BackendLocalStateService localState;
  late int port;
  var now = DateTime.utc(2026, 12);
  final configured = <String, OpenAiConfiguredSiwc>{};
  final transports = <String, _Transports>{};

  // Explicit fixture controls get their own fresh exact capture. No control
  // owner, binding or store is ever passed into a configured consumer.
  Future<SiwcManagedStore> controlStore(String record) async =>
      SiwcManagedStore.capture(
        client,
        recordId: record,
        hostId: await resolveSiwcHostId(localState),
      );
  Uri local(Uri uri) =>
      uri.replace(scheme: 'http', host: '127.0.0.1', port: port);
  SiwcHttp http() =>
      SiwcHttp.forTesting(local, timeout: const Duration(seconds: 30));

  Future<Object> run(String method, Map<Object?, Object?> payload) async {
    final record = (payload['record'] ?? 'work') as String;
    switch (method) {
      case 'attach':
        final store = await controlStore(record);
        try {
          await store.attach();
        } finally {
          await store.close();
        }
      case 'open':
        port = payload['port'] as int;
        final capture = OpenAiSiwcCapture(
          await client.captureCurrentConfiguration(),
        );
        try {
          for (final id in (payload['records'] as List).cast<String>()) {
            await configured[id]?.close();
            final observed = transports[id] = _Transports(port);
            configured[id] = OpenAiConfiguredSiwc(
              capture: capture,
              recordId: id,
              localState: localState,
              createHttp: observed.http,
              createInferenceClient: observed.inference,
              now: () => now,
            );
          }
        } finally {
          await capture.release();
        }
      case 'descriptor':
        final configuration = configured[record]!.configuration;
        return configuration.recordId == record &&
            configuration.displayName == payload['name'] &&
            configuration.providerId.value == payload['inference'] &&
            configuration.catalogProviderId.value == payload['catalog'];
      case 'coldInvocation':
        configured[record]!.inference.invoke(_request());
      case 'holdInferenceOpen':
        transports[record]!.holdInferenceOpen();
      case 'releaseInferenceOpen':
        transports[record]!.releaseInferenceOpen();
      case 'clock':
        now = DateTime.utc(
          2026,
          12,
        ).add(Duration(minutes: payload['minute'] as int));
      case 'authorize' || 'recover' || 'acquire' || 'signOut':
        final owner = await SiwcAuth.open(
          await controlStore(record),
          http: http(),
          now: () => now,
        );
        try {
          if (method == 'acquire') {
            await owner.bind().acquire();
          } else if (method == 'signOut') {
            return (await owner.signOut()).name;
          } else {
            await owner.authorize(
              browser: _Browser(port),
              createHttp: http,
              recovery: method == 'recover',
            );
          }
        } finally {
          await owner.retire();
        }
      case 'discover':
        final snapshot = await configured[record]!.catalog.listModels();
        return snapshot.models.single.modelId == 'fixture-model';
      case 'infer':
        final events = await configured[record]!.inference
            .invoke(_request())
            .toList();
        return events.lastOrNull?.terminal?.settlement ==
                ModelProviderSettlement.completed &&
            events.any((e) => e.output?.text == 'Hello.');
      case 'cleared' || 'forget':
        final store = await controlStore(record);
        try {
          if (method == 'forget') {
            await store.forget();
          } else {
            final observed = await store.observe();
            try {
              final state = observed.state;
              return state != null &&
                  state.status.name == 'signedOut' &&
                  state.session == null &&
                  state.lifecycle == null &&
                  state.priorRenewables.isEmpty &&
                  state.registration?.clientId == 'oaiapp_synthetic_test' &&
                  state.registration?.subject == 'subject-example' &&
                  state.registration?.issuer == siwcIssuer &&
                  state.hostId == store.hostId;
            } finally {
              await observed.release();
            }
          }
        } finally {
          await store.close();
        }
      case 'retire':
        await configured[record]!.close();
      case 'retiredTransports':
        return transports[record]!.allClosed;
      case 'captureCapacity':
        // Prove final release at the real host, before generation shutdown.
        final held = <AdeleCredentialCapture>[];
        try {
          for (var i = 0; i < (payload['count'] as int); i++) {
            held.add(await client.captureCurrentConfiguration());
          }
        } finally {
          for (final capture in held) {
            await capture.release();
          }
        }
      default:
        throw StateError('Unknown fixture control.');
    }
    return 'done';
  }
}

final class _Transports {
  _Transports(this.port);
  final int port;
  final _http = <_Http>[], _inference = <_Network>[];
  Completer<void>? _opening;

  void holdInferenceOpen() => _opening = Completer<void>();
  void releaseInferenceOpen() {
    _opening?.complete();
    _opening = null;
  }

  SiwcHttp http() {
    final client = _Http(port);
    _http.add(client);
    return client;
  }

  HttpClient inference() {
    final client = _Network(port, () => _opening?.future);
    _inference.add(client);
    return client;
  }

  bool get allClosed =>
      _http.isNotEmpty &&
      _inference.isNotEmpty &&
      _http.every((client) => client.closed) &&
      _inference.every((client) => client.closed);
}

final class _Http extends SiwcHttp {
  _Http(int port)
    : super.forTesting(
        (uri) => uri.replace(scheme: 'http', host: '127.0.0.1', port: port),
        timeout: const Duration(seconds: 30),
      );
  bool closed = false;
  @override
  void close() {
    closed = true;
    super.close();
  }
}

final class _Browser implements OpenAiBrowserLauncher {
  _Browser(this.port);
  final int port;

  @override
  Future<void> open(Uri url) async {
    final q = url.queryParameters;
    final callback = Uri.parse(q['redirect_uri']!);
    if (url.origin != siwcIssuer ||
        callback.scheme != 'http' ||
        callback.host != '127.0.0.1' ||
        callback.path != '/auth/callback') {
      throw StateError('Invalid authorization destination.');
    }
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final peer = await client.postUrl(
        Uri.http('127.0.0.1:$port', '/browser'),
      );
      peer.followRedirects = false;
      peer.write(jsonEncode(q));
      final result = await peer.close();
      if (result.statusCode != 200) {
        throw StateError('Synthetic authorization refused.');
      }
      final grant = jsonDecode(await utf8.decoder.bind(result).join()) as Map;
      final request = await client.getUrl(
        callback.replace(
          queryParameters: {
            'state': q['state']!,
            'client_id': grant['client_id'] as String,
            'code': grant['code'] as String,
          },
        ),
      );
      request.followRedirects = false;
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != 200) throw StateError('Callback refused.');
    } finally {
      client.close(force: true);
    }
  }
}

// The provider does not accept endpoint overrides on the SIWC route. Validate
// its original destination, then deliver its actual request to loopback only.
final class _Network implements HttpClient {
  _Network(this.port, this.opening);
  final _client = HttpClient()..findProxy = (_) => 'DIRECT';
  final int port;
  final Future<void>? Function() opening;
  bool closed = false;
  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    if (url.toString() != '$siwcResource/responses') {
      throw StateError('Unexpected inference endpoint.');
    }
    if (opening() case final gate?) await gate;
    return _client.postUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) {
    closed = true;
    _client.close(force: true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ModelProviderRequest _request() => ModelProviderRequest(
  model: 'fixture-model',
  instructions: 'Reply briefly.',
  input: [
    ModelProviderInput(
      kind: ModelProviderInputKind.message,
      message: ModelProviderMessage(
        role: ModelProviderMessageRole.user,
        content: [
          ModelProviderContent(
            kind: ModelProviderContentKind.text,
            text: 'Hello.',
          ),
        ],
      ),
      toolProposal: null,
      toolOutcome: null,
      itemId: null,
      nativeMetadata: null,
    ),
  ],
  tools: [],
  toolChoice: ModelProviderToolChoice.auto,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: {},
  nativeState: null,
  affinity: null,
);
