import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_contract/chatgpt_authentication.dart';
import 'package:openai_model_provider_backend/src/openai_authentication_controls.dart';
import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:openai_model_provider_backend/src/openai_configured_refresh.dart';

Future<void> main(List<String> arguments, Object? bootstrapMessage) =>
    runOpenAiBackend(arguments, bootstrapMessage);

// A compiled fixture can supply its system-browser adapter. Neither startup
// arguments nor forward requests select this adapter or an OAuth endpoint.
Future<void> runOpenAiBackend(
  List<String> arguments,
  Object? bootstrapMessage, {
  OpenAiBrowserLauncher browser = const DesktopOpenAiBrowserLauncher(),
}) async {
  if (arguments.isNotEmpty) {
    throw const FormatException(
      'OpenAI backend startup arguments are not supported.',
    );
  }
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
  if (defaultConfigurationContext is! String ||
      defaultConfigurationContext.isEmpty) {
    throw const FormatException(
      'Missing backend default configuration context.',
    );
  }
  final startupRecords = AdeleBackendRecords.fromBootstrap(bootstrapMessage);
  final infrastructureContext = bootstrapMessage['hostInfrastructureContext'];
  final hasGrant =
      infrastructureContext is String && infrastructureContext.isNotEmpty;
  if (!hasGrant && bootstrapMessage.containsKey('startupManagedCapture')) {
    throw const FormatException(
      'Missing managed capture infrastructure context.',
    );
  }
  final ReceivePort requests = ReceivePort();
  final hostRequests = AdeleHostRequestMultiplexer(send: responsePort.send);
  OpenAiConfiguredProviders? configuredProviders;
  final controls = OpenAiAuthenticationControls(
    () => configuredProviders!,
    browser: browser,
  );
  final router = AdeleConfigurationContextRouter.single(
    configurationContext: defaultConfigurationContext,
    serviceId: chatGptAuthenticationServiceId,
    dispatcher: ChatGptAuthenticationServiceDispatcher(
      controls,
      concurrent: true,
    ),
  );
  try {
    final credentials = hasGrant
        ? AdeleCredentialClient(
            hostRequests: hostRequests,
            hostInfrastructureContext: infrastructureContext,
          )
        : null;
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
    bootstrapPort.send(<String, Object?>{
      'kind': 'ready',
      'commandPort': requests.sendPort,
      'pluginBackendProtocolVersion': adelePluginBackendProtocolVersion,
      'capabilityExposures': [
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
      await router.close();
    } finally {
      requests.close();
    }
  }
}
