@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/backend_test_sdk.dart';

const String _openAiPluginId = 'dev.adele.openai';

void main() {
  late Directory artifacts;
  late String runtime;
  late File hostArtifact;
  late File pluginArtifact;

  setUpAll(() async {
    final Directory repository = Directory.current.parent.parent.parent.parent;
    artifacts = await Directory.systemTemp.createTemp('adele-stock-openai-');
    addTearDown(() => artifacts.delete(recursive: true));
    final sdk = backendTestSdk();
    runtime = sdk.aotRuntime;
    hostArtifact = File.fromUri(artifacts.uri.resolve('host.aot'));
    pluginArtifact = File.fromUri(artifacts.uri.resolve('openai.aot'));
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: hostArtifact,
      ),
      (
        entrypoint:
            'plugins/openai/packages/backend/bin/openai_model_provider_backend.dart',
        artifact: pluginArtifact,
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: 'stock-openai-test',
      );
    }
  });

  test(
    'empty stock backend ignores legacy environment and has no model routes',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final calls = <String>[];
      server.listen((request) async {
        calls.add(request.uri.path);
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';
      final legacy = Directory.fromUri(artifacts.uri.resolve('legacy/'))
        ..createSync();
      final file = File.fromUri(legacy.uri.resolve('credential-canary.json'))
        ..writeAsStringSync('not a credential')
        ..setLastAccessedSync(DateTime.utc(2000));
      final accessedBefore = file.lastAccessedSync();
      final host = await PluginBackendHost.start(
        dartaotruntimeExecutable: runtime,
        hostArtifactPath: hostArtifact.path,
        environment: {
          'OPENAI_API_KEY': 'inherited-key-must-not-be-used',
          'ADELE_OPENAI_ENDPOINT': '$origin/public/responses',
          'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE': file.path,
          'ADELE_OPENAI_CHATGPT_CLIENT_ID': 'ignored-client',
          'ADELE_OPENAI_CHATGPT_EXPERIMENTAL_CODEX_CLIENT': '1',
          'ADELE_OPENAI_CHATGPT_INSTANCE_ID': 'ignored-instance',
          'ADELE_OPENAI_CHATGPT_OAUTH_ISSUER': origin,
          'ADELE_OPENAI_CHATGPT_REDIRECT_URI': '$origin/auth/callback',
          'ADELE_OPENAI_CHATGPT_ENDPOINT': '$origin/chatgpt/responses',
        },
      );
      addTearDown(host.close);
      final connection = await host.startPlugin(
        pluginId: _openAiPluginId,
        artifactUri: pluginArtifact.uri,
      );
      final registry = CapabilityRegistry();
      final activation = await PluginCapabilityActivation.registerAdvertised(
        connection: connection,
        registry: registry,
      );
      addTearDown(activation.close);
      expect(connection.capabilityExposures, isEmpty);
      expect(registry.providersFor(modelProviderCapability), isEmpty);
      expect(registry.providersFor(modelCatalogCapability), isEmpty);
      for (final (context, code) in [
        (connection.defaultConfigurationContext, 'service_unavailable'),
        (
          connection.configurationContext('chatgpt-experimental'),
          'configuration_context_unavailable',
        ),
      ]) {
        final unavailable = throwsA(
          isA<PluginRemoteFailure>().having((e) => e.code, 'code', code),
        );
        await expectLater(
          ModelProviderServiceClient(
            connection.channelFor(context, modelProviderServiceId),
          ).invoke(_request()).toList(),
          unavailable,
        );
        await expectLater(
          ModelCatalogServiceClient(
            connection.channelFor(context, modelCatalogServiceId),
          ).listModels(),
          unavailable,
        );
      }
      await activation.close();
      expect(connection.isClosed, isTrue);
      expect(host.isClosed, isFalse);
      expect(calls, isEmpty);
      expect(file.lastAccessedSync(), accessedBefore);
      expect(legacy.listSync().map((e) => e.path), [file.path]);
    },
  );

  test('nonempty stock arguments fail without echoing configuration', () async {
    const canary = 'sensitive-startup-argument-canary';
    final diagnostics = <String>[];
    final host = await PluginBackendHost.start(
      dartaotruntimeExecutable: runtime,
      hostArtifactPath: hostArtifact.path,
      onDiagnostic: diagnostics.add,
    );
    addTearDown(host.close);
    for (final arguments in [
      ['--chatgpt-only'],
      [
        '--chatgpt-only',
        jsonEncode({
          'credentialFile': '${artifacts.path}/$canary',
          'clientId': 'unused',
        }),
      ],
      ['--chatgpt-only', '{"credentialFile":"$canary"'],
      ['--unknown', canary],
    ]) {
      await expectLater(
        host.startPlugin(
          pluginId: _openAiPluginId,
          artifactUri: pluginArtifact.uri,
          arguments: arguments,
        ),
        throwsA(
          isA<PluginRemoteFailure>()
              .having(
                (e) => e.message,
                'message',
                contains('OpenAI backend startup arguments are not supported.'),
              )
              .having((e) => e.toString(), 'redacted', isNot(contains(canary)))
              .having((e) => e.details, 'details', isEmpty),
        ),
      );
    }
    await host.close();
    expect(diagnostics.join(), isNot(contains(canary)));
  });
}

ModelProviderRequest _request() => ModelProviderRequest(
  historicalReplay: const [],
  model: 'not-selected',
  instructions: 'No inference route is configured.',
  input: const <ModelProviderInput>[],
  tools: const <ModelProviderTool>[],
  toolChoice: ModelProviderToolChoice.none,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: const <String, Object?>{},
  nativeState: null,
  affinity: null,
);
