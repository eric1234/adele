@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_inference_context.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/backend_test_sdk.dart';
import '../../../../../app/test/support/remote_inference_context_fixture.dart';

const _agentsId = 'dev.adele.plugin.agents-md';
const _agentsSource = 'dev.adele.plugin.agents-md.instructions';
const _bound = Duration(seconds: 10);

void main() {
  late Directory artifacts;
  late File hostArtifact;
  late File agentsArtifact;
  late String aotRuntime;

  setUpAll(() async {
    final repository = Directory.current.parent.parent.parent.parent;
    artifacts = await Directory.systemTemp.createTemp(
      'adele-remote-agents-md-',
    );
    addTearDown(() => artifacts.delete(recursive: true));
    final sdk = backendTestSdk();
    aotRuntime = sdk.aotRuntime;
    hostArtifact = File.fromUri(artifacts.uri.resolve('host.aot'));
    agentsArtifact = File.fromUri(artifacts.uri.resolve('agents.aot'));
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: hostArtifact,
      ),
      (
        entrypoint:
            'plugins/agents_md/packages/backend/bin/agents_md_backend.dart',
        artifact: agentsArtifact,
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: 'remote-agents-md-integration',
      );
    }
  });

  late PluginBackendHost host;
  late CapabilityRegistry capabilities;
  late ExtensionRegistry extensions;
  late InferenceTestFiles files;
  late InferenceTestContext context;
  late StrategyInferenceMaterial strategy;

  setUp(() async {
    host = await PluginBackendHost.start(
      dartaotruntimeExecutable: aotRuntime,
      hostArtifactPath: hostArtifact.path,
    );
    addTearDown(host.close);
    capabilities = CapabilityRegistry();
    extensions = ExtensionRegistry();
    files = InferenceTestFiles();
    context = InferenceTestContext(files);
    strategy = inferenceTestStrategy();
  });

  Future<PluginBackendActivation> startAgents() async {
    final connection = await host.startPlugin(
      pluginId: _agentsId,
      artifactUri: agentsArtifact.uri,
    );
    addTearDown(connection.close);
    final activation = await PluginBackendActivation.registerAdvertised(
      connection: connection,
      capabilities: capabilities,
      extensions: extensions,
      adapters: createRemoteExtensionAdapters(),
    );
    addTearDown(activation.close);
    return activation;
  }

  Future<InferenceContextSnapshot> compose() => InferenceContextComposer(
    extensions,
  ).compose(strategyMaterial: strategy, sourceContext: context).timeout(_bound);

  test('real AGENTS advertisement composes exact text, semantics and revision; '
      'new snapshots reread only the captured read facet', () async {
    final activation = await startAgents();
    final connection = activation.connection;
    expect(connection.pluginId, _agentsId);
    expect(connection.capabilityExposures, isEmpty);
    expect(connection.extensionExposures.single.toMap(), {
      'extensionPointId': inferenceContextSources.value,
      'extensionId': _agentsSource,
      'serviceId': remoteInferenceContextSourceServiceId,
      'configurationContext': 'default',
      'metadata': {'failureMode': 'required'},
    });
    expect(context.requested, isEmpty);
    expect(
      files.paths,
      isEmpty,
      reason: 'Activation grants no read authority.',
    );

    files.text = ' \r\n# Root guidance\r\n  Preserve these exact bytes.\n';
    final first = await compose();
    final result = first.sourceResults.single;
    expect(result.sourceId.value, _agentsSource);
    expect(result.failureMode, InferenceContextFailureMode.required);
    expect(result.status, InferenceContextSourceStatus.contributed);
    expect(result.failure, isNull);
    expect(result.materials.map((item) => item.key), [
      'semantics',
      'AGENTS.md',
    ]);
    expect(result.materials.first.text, contains('Session Environment root'));
    expect(
      result.materials.first.text,
      contains(
        'Explicit user instructions and direct user requests take precedence',
      ),
    );
    expect(result.materials.first.revision, isNull);
    expect(result.materials.last.text, files.text);
    expect(result.materials.last.revision, files.revision);
    expect(first.input.single, same(strategy.input.single));
    expect(
      renderInferenceInstructions(first),
      '${strategy.instructions}\n\n${result.materials.first.text}\n\n${files.text}',
    );
    expect(renderInferenceInstructions(first), isNot(contains(files.revision)));
    expect(files.paths, ['AGENTS.md']);
    expect(files.validations, 3);
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);

    final originalText = files.text;
    files.text = 'Changed root guidance.\n';
    files.revision = 'opaque-revision-2';
    final second = await compose();
    expect(second.sourceResults.single.materials.last.text, files.text);
    expect(second.sourceResults.single.materials.last.revision, files.revision);
    expect(first.sourceResults.single.materials.last.text, originalText);
    expect(
      first.sourceResults.single.materials.last.revision,
      'opaque-revision-1',
    );
    expect(files.paths, ['AGENTS.md', 'AGENTS.md']);
    expect(context.requested, [
      AuthorizedEnvironmentFileReadFacet,
      AuthorizedEnvironmentFileReadFacet,
    ]);
    expect(
      () => first.sourceResults.single.materials.clear(),
      throwsUnsupportedError,
    );
    await activation.close();
    expect(first.sourceResults.single.materials.last.text, originalText);
  });

  for (final text in <String?>[null, '', ' \t\r\n']) {
    test(
      'real AGENTS ${text == null ? 'not_found' : 'blank ${jsonEncode(text)}'} '
      'is successful empty output over generated reverse transport',
      () async {
        await startAgents();
        files.text = text;
        final snapshot = await compose();
        expect(
          snapshot.sourceResults.single.status,
          InferenceContextSourceStatus.empty,
        );
        expect(snapshot.sourceResults.single.failure, isNull);
        expect(snapshot.sourceResults.single.materials, isEmpty);
        expect(renderInferenceInstructions(snapshot), strategy.instructions);
        expect(snapshot.input.single, same(strategy.input.single));
        expect(files.paths, ['AGENTS.md']);
        expect(files.validations, 3);
        expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
      },
    );
  }

  test(
    'non-absence Environment failure aborts the required real AGENTS source',
    () async {
      await startAgents();
      files.failure = const EnvironmentFailure(
        code: 'permission_denied',
        message: 'The authorized provider refused this read.',
        details: {'relativePath': 'AGENTS.md', 'evidence': 'provider-failure'},
      );
      await expectLater(
        compose(),
        throwsA(requiredRemoteSourceFailure(_agentsSource)),
      );
      expect(files.paths, ['AGENTS.md']);
      expect(files.validations, 2);
      expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
    },
  );
}
