@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/backend_test_sdk.dart';

const String _openAiPluginId = 'dev.adele.openai';
const String _chatGptProviderId = 'dev.adele.openai.chatgpt-experimental';
const String _apiKeyProviderId = 'dev.adele.openai.api-key';

void main() {
  group('real backend activation', () {
    late Directory artifacts;
    late String runtime;
    late File hostArtifact;
    late File pluginArtifact;

    setUpAll(() async {
      final Directory repository =
          Directory.current.parent.parent.parent.parent;
      artifacts = await Directory.systemTemp.createTemp('adele-stock-openai-');
      addTearDown(() => artifacts.delete(recursive: true));
      final sdk = backendTestSdk();
      runtime = sdk.aotRuntime;
      hostArtifact = File.fromUri(artifacts.uri.resolve('host.aot'));
      pluginArtifact = File.fromUri(artifacts.uri.resolve('openai.aot'));
      for (final target in [
        (
          entrypoint:
              'packages/plugin_backend_host/bin/adele_backend_host.dart',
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

    for (final String? clientId in [null, 'authorized-stock-client']) {
      test(
        'registers only ChatGPT with ${clientId == null ? 'explicit experimental opt-in' : 'configured client'}',
        () async {
          final PluginBackendHost host = await PluginBackendHost.start(
            dartaotruntimeExecutable: runtime,
            hostArtifactPath: hostArtifact.path,
            environment: const <String, String>{
              'OPENAI_API_KEY': 'inherited-api-key',
              'ADELE_OPENAI_ENDPOINT': 'invalid-inherited-api-endpoint',
              'ADELE_OPENAI_CHATGPT_CLIENT_ID': 'invalid\nclient',
              'ADELE_OPENAI_CHATGPT_OAUTH_ISSUER': 'invalid-inherited-issuer',
              'ADELE_OPENAI_CHATGPT_REDIRECT_URI': 'invalid-inherited-redirect',
              'ADELE_OPENAI_CHATGPT_ENDPOINT': 'invalid-inherited-endpoint',
            },
          );
          addTearDown(host.close);
          final CapabilityRegistry registry = CapabilityRegistry();
          final File missingCredential = File(
            '${artifacts.path}/missing-credential.json',
          );
          final PluginBackendConnection connection = await host.startPlugin(
            pluginId: _openAiPluginId,
            artifactUri: pluginArtifact.uri,
            arguments: [
              '--chatgpt-only',
              jsonEncode({
                'credentialFile': missingCredential.path,
                if (clientId != null)
                  'clientId': clientId
                else
                  'experimentalCodexClient': true,
                'instanceId': 'test-instance',
                'endpoint': 'http://127.0.0.1:1/responses',
              }),
            ],
          );
          addTearDown(connection.close);
          final PluginCapabilityActivation activation =
              await PluginCapabilityActivation.registerAdvertised(
                connection: connection,
                registry: registry,
              );
          addTearDown(activation.close);
          final ProviderDescriptor provider = registry
              .providersFor(modelProviderCapability)
              .single;
          expect(provider.id, ProviderId(_chatGptProviderId));
          expect(provider.pluginId, _openAiPluginId);
          expect(provider.serviceId, modelProviderServiceId);
          expect(provider.displayName, 'Experimental ChatGPT');
          expect(missingCredential.existsSync(), isFalse);

          await expectLater(
            ModelProviderServiceClient(
              activation.connection.channelFor(
                activation.connection.defaultConfigurationContext,
                modelProviderServiceId,
              ),
            ).invoke(_request()).toList(),
            throwsA(
              isA<PluginRemoteFailure>().having(
                (error) => error.code,
                'code',
                'configuration_context_unavailable',
              ),
            ),
          );
          final ProviderBinding binding = registry.resolve(
            modelProviderCapability,
          );
          final List<ModelProviderEvent> events =
              await ModelProviderServiceClient(
                binding.streamChannel,
              ).invoke(_request()).toList();
          expect(
            events.single.terminal?.failure?.providerCode,
            'missing_credentials',
          );
          expect(
            events.single.terminal?.failure?.kind,
            ModelProviderFailureKind.authentication,
          );
          await activation.close();
          expect(activation.connection.isClosed, isTrue);
          expect(registry.providersFor(modelProviderCapability), isEmpty);
          expect(
            () => binding.streamChannel,
            throwsA(isA<ProviderUnavailable>()),
          );
          expect(host.isClosed, isFalse);
        },
      );
    }

    for (final fixture in [
      (providerId: _chatGptProviderId, apiKey: false, chatGpt: true),
      (providerId: _apiKeyProviderId, apiKey: true, chatGpt: false),
      (providerId: _chatGptProviderId, apiKey: true, chatGpt: true),
      (providerId: _apiKeyProviderId, apiKey: true, chatGpt: true),
    ]) {
      test('backend selection ${fixture.providerId} retains online contexts '
          'apiKey=${fixture.apiKey} chatGpt=${fixture.chatGpt}', () async {
        final PluginBackendHost host = await PluginBackendHost.start(
          dartaotruntimeExecutable: runtime,
          hostArtifactPath: hostArtifact.path,
          environment: {
            'OPENAI_API_KEY': fixture.apiKey ? 'fixture-api-key' : '',
            'ADELE_OPENAI_ENDPOINT': 'http://127.0.0.1:1/responses',
            'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE':
                '${artifacts.path}/missing-credential.json',
            'ADELE_OPENAI_CHATGPT_CLIENT_ID': fixture.chatGpt ? 'fixture' : '',
            'ADELE_OPENAI_CHATGPT_EXPERIMENTAL_CODEX_CLIENT': '0',
            'ADELE_OPENAI_CHATGPT_INSTANCE_ID': 'fixture',
            'ADELE_OPENAI_CHATGPT_OAUTH_ISSUER': 'http://127.0.0.1:1',
            'ADELE_OPENAI_CHATGPT_REDIRECT_URI':
                'http://localhost:1455/auth/callback',
            'ADELE_OPENAI_CHATGPT_ENDPOINT': 'http://127.0.0.1:1/responses',
          },
        );
        addTearDown(host.close);
        final CapabilityRegistry registry = CapabilityRegistry();
        final PluginCapabilityActivation activation =
            await PluginCapabilityActivation.registerAdvertised(
              connection: await host.startPlugin(
                pluginId: _openAiPluginId,
                artifactUri: pluginArtifact.uri,
              ),
              registry: registry,
            );
        addTearDown(activation.close);
        expect(
          registry
              .providersFor(modelProviderCapability)
              .map((provider) => provider.id.value),
          unorderedEquals([
            if (fixture.apiKey) _apiKeyProviderId,
            if (fixture.chatGpt) _chatGptProviderId,
          ]),
        );
        final ProviderBinding selected = registry.resolve(
          modelProviderCapability,
          providerId: ProviderId(fixture.providerId),
        );
        expect(selected.provider.id.value, fixture.providerId);
        expect(() => selected.streamChannel, returnsNormally);
        await activation.close();
        expect(registry.providersFor(modelProviderCapability), isEmpty);
        expect(
          () => selected.streamChannel,
          throwsA(isA<ProviderUnavailable>()),
        );
        expect(host.isClosed, isFalse);
      });
    }
  });
}

ModelProviderRequest _request() => ModelProviderRequest(
  model: 'gpt-6-astra',
  instructions: 'Do not make a network request without credentials.',
  input: const <ModelProviderInput>[],
  tools: const <ModelProviderTool>[],
  toolChoice: ModelProviderToolChoice.none,
  maxOutputTokens: null,
  reasoningEffort: null,
  providerOptions: const <String, Object?>{},
  nativeState: null,
  affinity: null,
);
