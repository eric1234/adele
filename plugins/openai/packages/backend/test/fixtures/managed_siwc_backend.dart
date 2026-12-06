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
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/openai_chatgpt_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';

// Deliberately not a stock backend. No services are advertised; only fixed
// evidence labels cross its controller port. OAuth still uses the real loopback
// callback, token verifier and SIWC HTTP operations, redirected to a test peer.
Future<void> main(List<String> arguments, Object? bootstrapMessage) async {
  final bootstrap = bootstrapMessage! as Map;
  final responses = bootstrap['responsePort'] as SendPort;
  final requests = AdeleHostRequestMultiplexer(send: responses.send);
  final client = AdeleCredentialClient(
    hostRequests: requests,
    hostInfrastructureContext: bootstrap['hostInfrastructureContext'] as String,
  );
  final commands = ReceivePort();
  final fixture = _Fixture(client);
  (bootstrap['bootstrapPort'] as SendPort).send({
    'kind': 'ready',
    'commandPort': commands.sendPort,
    'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
  });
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
    fixture.closeClients();
  }
}

final class _Fixture {
  _Fixture(this.client);
  final AdeleCredentialClient client;
  static const host = 'urn:uuid:f8c46758-4774-4e39-a4e2-9085b95dd724';
  late int port;
  var now = DateTime.utc(2026, 12);
  SiwcAuth? owner;
  OpenAiModelProvider? provider;
  SiwcModelCatalog? catalog;
  late final network = _Network();

  Future<SiwcManagedStore> capture() =>
      SiwcManagedStore.capture(client, recordId: 'work', hostId: host);
  Uri local(Uri uri) =>
      uri.replace(scheme: 'http', host: '127.0.0.1', port: port);
  SiwcHttp http() =>
      SiwcHttp.forTesting(local, timeout: const Duration(seconds: 30));

  void closeClients() {
    catalog?.close();
    provider?.close();
    network.close();
  }

  void bind() {
    catalog?.close();
    provider?.close();
    final binding = owner!.bind();
    catalog = SiwcModelCatalog(binding, http: http());
    provider = OpenAiModelProvider.siwc(
      authorization: binding,
      httpClient: network,
    );
  }

  Future<Object> run(String method, Map<Object?, Object?> payload) async {
    switch (method) {
      case 'attach':
        final store = await capture();
        try {
          await store.attach();
        } finally {
          await store.close();
        }
      case 'open':
        port = payload['port'] as int;
        network.port = port;
        final store = await capture();
        try {
          owner = await SiwcAuth.open(store, http: http(), now: () => now);
        } catch (_) {
          await store.close();
          rethrow;
        }
        bind();
      case 'clock':
        now = DateTime.utc(
          2026,
          12,
        ).add(Duration(minutes: payload['minute'] as int));
      case 'authorize' || 'recover':
        await owner!.authorize(
          browser: _Browser(port),
          createHttp: http,
          recovery: method == 'recover',
        );
        bind();
      case 'discover':
        final snapshot = await catalog!.listModels();
        return snapshot.models.single.modelId == 'fixture-model';
      case 'infer':
        final events = await provider!.invoke(_request()).toList();
        return events.last.terminal?.settlement ==
            ModelProviderSettlement.completed;
      case 'signOut':
        return (await owner!.signOut()).name;
      case 'acquire':
        await owner!.bind().acquire();
      case 'cleared' || 'forget':
        final store = await capture();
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
                  state.hostId == host;
            } finally {
              await observed.release();
            }
          }
        } finally {
          await store.close();
        }
      case 'retire':
        await owner!.retire();
        closeClients();
      default:
        throw StateError('Unknown fixture control.');
    }
    return 'done';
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
  final _client = HttpClient()..findProxy = (_) => 'DIRECT';
  late int port;
  @override
  Future<HttpClientRequest> postUrl(Uri url) {
    if (url.toString() != '$siwcResource/responses') {
      throw StateError('Unexpected inference endpoint.');
    }
    return _client.postUrl(Uri.http('127.0.0.1:$port', url.path));
  }

  @override
  void close({bool force = false}) => _client.close(force: true);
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
