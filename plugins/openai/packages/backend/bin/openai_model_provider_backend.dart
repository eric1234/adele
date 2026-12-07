import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_contract/chatgpt_authentication.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/openai_authentication_controls.dart';
import 'package:openai_model_provider_backend/src/openai_chatgpt_auth.dart';

Future<void> main(List<String> arguments, Object? bootstrapMessage) =>
    runOpenAiBackend(arguments, bootstrapMessage);

// A compiled fixture can supply its system-browser adapter. Neither startup
// arguments nor forward requests select this adapter or an OAuth endpoint.
Future<void> runOpenAiBackend(
  List<String> arguments,
  Object? bootstrapMessage, {
  OpenAiBrowserLauncher browser = const DesktopOpenAiBrowserLauncher(),
}) async {
  if (bootstrapMessage is! Map) {
    throw StateError('Missing ADELE backend-host bootstrap metadata.');
  }
  final Object? bootstrapPort = bootstrapMessage['bootstrapPort'];
  final Object? responsePort = bootstrapMessage['responsePort'];
  if (bootstrapPort is! SendPort || responsePort is! SendPort) {
    throw const FormatException('Invalid backend bootstrap ports.');
  }
  final Object? defaultConfigurationContext =
      bootstrapMessage['defaultConfigurationContext'];
  if (defaultConfigurationContext is! String) {
    throw const FormatException(
      'Missing backend default configuration context.',
    );
  }
  final startupRecords = AdeleBackendRecords.fromBootstrap(bootstrapMessage);
  final bool startupArgumentsOnly =
      bootstrapMessage['startupArgumentsOnly'] == true;
  final Map<String, String> environment = _configurationEnvironment(
    arguments,
    startupArgumentsOnly: startupArgumentsOnly,
  );
  String? configured(String name) {
    final String? value = environment[name];
    return value == null || value.trim().isEmpty ? null : value;
  }

  Uri? configuredUri(String name) {
    final String? value = configured(name);
    if (value == null) return null;
    final Uri uri = Uri.parse(value);
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasFragment) {
      throw const FormatException('Invalid backend configuration URI.');
    }
    return uri;
  }

  final String? apiKey = configured('OPENAI_API_KEY');
  final String? credentialFile = configured(
    'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE',
  );
  final bool chatGptConfigured =
      arguments.length == 2 ||
      configured('ADELE_OPENAI_CHATGPT_CLIENT_ID') != null ||
      environment[openAiExperimentalCodexClientEnvironment] == '1';
  OpenAiOAuthClient? oauth;
  OpenAiModelProvider? apiKeyProvider;
  OpenAiModelProvider? chatGptProvider;
  try {
    if (apiKey != null) {
      apiKeyProvider = OpenAiModelProvider(
        apiKey: apiKey,
        endpoint: configuredUri('ADELE_OPENAI_ENDPOINT'),
      );
    }
    if (chatGptConfigured) {
      if (credentialFile == null || credentialFile.contains('\u0000')) {
        throw const FormatException('A credential file path is required.');
      }
      final OpenAiOAuthClientIdentity identity = openAiOAuthClientIdentity(
        environment,
        allowDevelopmentFallback: false,
      );
      if (identity.experimentalCodexClient) {
        stderr.writeln(
          'EXPERIMENTAL OPT-IN: using the source-visible Codex OAuth public '
          'client. This identity is not an ADELE registration or documented '
          'OpenAI third-party contract.',
        );
      }
      oauth = OpenAiOAuthClient(
        configuration: OpenAiOAuthConfiguration(
          clientId: identity.clientId,
          issuer: configuredUri('ADELE_OPENAI_CHATGPT_OAUTH_ISSUER'),
          redirectUri:
              configuredUri('ADELE_OPENAI_CHATGPT_REDIRECT_URI') ??
              Uri.parse('http://localhost:1455/auth/callback'),
          authorizationParameters: openAiChatGptAuthorizationParameters,
        ),
      );
      final OpenAiChatGptAuth auth = OpenAiChatGptAuth(
        instanceId: openAiChatGptInstanceId(environment),
        store: FileOpenAiCredentialStore(File(credentialFile)),
        oauth: oauth,
      );
      chatGptProvider = OpenAiModelProvider.chatGpt(
        auth: auth,
        endpoint: configuredUri('ADELE_OPENAI_CHATGPT_ENDPOINT'),
      );
    }
  } on Object {
    apiKeyProvider?.close();
    chatGptProvider?.close();
    oauth?.close();
    // URI/argument exceptions may contain configuration values or credentials.
    throw StateError(
      'Invalid OpenAI backend configuration. Check the API key, ChatGPT '
      'credential-file path, OAuth client ID or explicit Codex client opt-in, '
      'and public OAuth/endpoint settings.',
    );
  }
  final ReceivePort requests = ReceivePort();
  final hostRequests = AdeleHostRequestMultiplexer(send: responsePort.send);
  AdeleConfigurationContextRouter? router;
  OpenAiConfiguredProviders? configuredProviders;
  final controls = OpenAiAuthenticationControls(
    () => configuredProviders!,
    browser: browser,
  );
  try {
    if (apiKeyProvider != null &&
        chatGptProvider != null &&
        defaultConfigurationContext == openAiChatGptConfigurationContext) {
      throw StateError('Conflicting OpenAI configuration contexts.');
    }
    final infrastructureContext = bootstrapMessage['hostInfrastructureContext'];
    final hasGrant =
        infrastructureContext is String && infrastructureContext.isNotEmpty;
    if (!hasGrant && bootstrapMessage.containsKey('startupManagedCapture')) {
      throw const FormatException(
        'Missing managed capture infrastructure context.',
      );
    }
    final credentials = hasGrant
        ? AdeleCredentialClient(
            hostRequests: hostRequests,
            hostInfrastructureContext: infrastructureContext,
          )
        : null;
    router = AdeleConfigurationContextRouter(
      contexts: <String, Map<String, AdeleBackendDispatcher>>{
        defaultConfigurationContext: <String, AdeleBackendDispatcher>{
          chatGptAuthenticationServiceId:
              ChatGptAuthenticationServiceDispatcher(
                controls,
                concurrent: true,
              ),
          if (apiKeyProvider != null)
            modelProviderServiceId: ModelProviderServiceDispatcher(
              apiKeyProvider,
            ),
          if (chatGptProvider != null &&
              defaultConfigurationContext == openAiChatGptConfigurationContext)
            modelProviderServiceId: ModelProviderServiceDispatcher(
              chatGptProvider,
            ),
        },
        if (chatGptProvider != null &&
            defaultConfigurationContext != openAiChatGptConfigurationContext)
          openAiChatGptConfigurationContext: <String, AdeleBackendDispatcher>{
            modelProviderServiceId: ModelProviderServiceDispatcher(
              chatGptProvider,
            ),
          },
      },
    );
    configuredProviders = OpenAiConfiguredProviders(
      router: router,
      defaultConfigurationContext: defaultConfigurationContext,
      credentials: credentials,
      publisher: hasGrant
          ? AdeleCapabilityPublisher(
              hostRequests: hostRequests,
              hostInfrastructureContext: infrastructureContext,
            )
          : null,
      localState: hasGrant
          ? BackendLocalStateServiceClient(
              hostRequests.bindInfrastructure(
                hostInfrastructureContext: infrastructureContext,
                serviceId: backendLocalStateServiceId,
              ),
            )
          : null,
      startupRecords: startupRecords,
      startupManagedCapture: credentials?.takeStartupManagedCapture(
        bootstrapMessage,
      ),
      onRejected: (id, code) =>
          stderr.writeln('OpenAI provider record "$id" rejected ($code).'),
    );
    if (!startupArgumentsOnly &&
        arguments.isEmpty &&
        apiKey == null &&
        !chatGptConfigured &&
        configuredProviders.initialExposures.isEmpty) {
      throw StateError(
        'Without configured providers the OpenAI backend requires a nonblank OPENAI_API_KEY '
        'or an experimental ChatGPT credential file and OAuth client.',
      );
    }
    bootstrapPort.send(<String, Object?>{
      'kind': 'ready',
      'commandPort': requests.sendPort,
      'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
      'capabilityExposures': [
        if (apiKeyProvider != null)
          AdeleCapabilityExposure(
            providerId: openAiApiKeyProviderId,
            capabilityId: modelProviderCapability.id.value,
            capabilityMajorVersion: modelProviderCapability.majorVersion,
            serviceId: modelProviderServiceId,
            displayName: 'OpenAI API Key',
            configurationContext: defaultConfigurationContext,
          ).toMap(),
        if (chatGptProvider != null)
          AdeleCapabilityExposure(
            providerId: openAiChatGptProviderId,
            capabilityId: modelProviderCapability.id.value,
            capabilityMajorVersion: modelProviderCapability.majorVersion,
            serviceId: modelProviderServiceId,
            displayName: 'Experimental ChatGPT',
            configurationContext: openAiChatGptConfigurationContext,
          ).toMap(),
        for (final exposure in configuredProviders.initialExposures)
          exposure.toMap(),
      ],
    });
    final manager = configuredProviders;
    scheduleMicrotask(() => unawaited(manager.releaseStartupCreator()));
    await for (final Object? request in requests) {
      if (hostRequests.handleResponse(request)) continue;
      if (request is! Map) continue;
      if (!request.containsKey('serviceId') &&
          request['method'] == 'shutdown' &&
          request['requestId'] is int) {
        final controlDrain = controls.close();
        hostRequests.close();
        await Future.wait([controlDrain, configuredProviders.close()]);
        responsePort.send(<String, Object?>{
          'kind': 'response',
          'requestId': request['requestId'],
          'ok': true,
          'payload': <String, Object?>{'stopping': true},
        });
        requests.close();
        continue;
      }
      if (request['serviceId'] == openAiConfigurationServiceId) {
        unawaited(
          configuredProviders.handleControl(request, responsePort.send),
        );
        continue;
      }
      unawaited(router.handle(request, responsePort.send));
    }
  } finally {
    final controlDrain = controls.close();
    hostRequests.close();
    try {
      await Future.wait([
        controlDrain,
        if (configuredProviders != null) configuredProviders.close(),
      ]);
      await router?.close();
    } finally {
      requests.close();
      apiKeyProvider?.close();
      chatGptProvider?.close();
      oauth?.close();
    }
  }
}

Map<String, String> _configurationEnvironment(
  List<String> arguments, {
  required bool startupArgumentsOnly,
}) {
  if (arguments.isEmpty) {
    return startupArgumentsOnly
        ? const <String, String>{}
        : Platform.environment;
  }
  try {
    // Plugin-local startup contract: a file path and public configuration only.
    // Supplying any arguments disables environment fallback, including API keys.
    if (arguments.length == 1 && arguments.single == '--chatgpt-only') {
      return const <String, String>{};
    }
    if (arguments.length != 2 || arguments.first != '--chatgpt-only') {
      throw const FormatException();
    }
    final Object? decoded = jsonDecode(arguments[1]);
    if (decoded is! Map<String, Object?>) throw const FormatException();
    const Map<String, String> fields = <String, String>{
      'credentialFile': 'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE',
      'clientId': 'ADELE_OPENAI_CHATGPT_CLIENT_ID',
      'instanceId': 'ADELE_OPENAI_CHATGPT_INSTANCE_ID',
      'issuer': 'ADELE_OPENAI_CHATGPT_OAUTH_ISSUER',
      'redirectUri': 'ADELE_OPENAI_CHATGPT_REDIRECT_URI',
      'endpoint': 'ADELE_OPENAI_CHATGPT_ENDPOINT',
    };
    final Map<String, String> environment = <String, String>{};
    for (final MapEntry<String, Object?> entry in decoded.entries) {
      if (entry.key == 'experimentalCodexClient') {
        if (entry.value is! bool) throw const FormatException();
        environment[openAiExperimentalCodexClientEnvironment] =
            entry.value == true ? '1' : '0';
        continue;
      }
      final String? name = fields[entry.key];
      final Object? value = entry.value;
      if (name == null ||
          value is! String ||
          value.trim().isEmpty ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
        throw const FormatException();
      }
      environment[name] = value;
    }
    if (!environment.containsKey('ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE')) {
      throw const FormatException();
    }
    return environment;
  } on Object {
    throw StateError(
      'Invalid OpenAI backend startup arguments. Expected --chatgpt-only and '
      'a JSON object containing a credential-file path and public ChatGPT '
      'configuration only; inline credentials are not accepted.',
    );
  }
}
