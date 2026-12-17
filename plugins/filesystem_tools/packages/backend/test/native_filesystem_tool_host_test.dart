import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/model_tool_host_fixture.dart';
import '../../../../../app/test/support/native_tool_effects.dart';

void main() {
  registerNativeToolEffects(const FilesystemToolsPlugin().activate, const {
    'read_file': (ToolEffect.fileRead, {'path': 'source.dart'}),
    'apply_patch': (
      ToolEffect.fileMutation,
      {
        'relativePath': 'source.dart',
        'expectedRevision': 'observed-revision',
        'edits': [
          {'search': 'before', 'replace': 'after'},
        ],
      },
    ),
    'create_file': (
      ToolEffect.fileMutation,
      {'relativePath': 'new.dart', 'content': 'new source'},
    ),
    'delete_file': (
      ToolEffect.fileMutation,
      {'relativePath': 'source.dart', 'expectedRevision': 'observed-revision'},
    ),
  });

  for (final supported in [true, false]) {
    test(
      'native Session dispatch uses only the external reader (supported: $supported)',
      () async {
        final provider = _ExternalProvider();
        final fixture = await createModelToolHostFixture(
          selectedProvider: supported ? provider : null,
        );
        addTearDown(fixture.lifecycle.close);
        addTearDown(
          const FilesystemToolsPlugin().activate(fixture.extensions).close,
        );
        final catalog = await buildModelToolCatalogForSession(
          sessionId: fixture.sessionId,
          environmentRuntime: fixture.runtime,
          extensions: fixture.extensions,
        );
        final run = AgentRun(
          id: RunId('native-read'),
          sessionId: fixture.sessionId,
        )..start();
        final resolved = await const ToolInvocationResolver().resolve(
          invocationId: ToolInvocationId('read'),
          proposal: ProviderToolProposal(
            providerCallId: 'call',
            alias: 'read_file',
            arguments: {'path': '/sdk/./source.dart'},
          ),
          tools: catalog.materialize(),
          sessionId: run.sessionId,
          runId: run.id,
        );
        final allowed = await const ToolPolicyGate().evaluate(
          invocation: (resolved as ResolvedToolProposal).invocation,
          policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          interruptionId: RunInterruptionId('unused'),
        );
        expect(allowed.effects.targets.single.scope, FileSystemScope.external);
        expect(provider.calls, isEmpty);
        final result = await collectToolExecution(
          run.startToolExecution(allowed as ToolExecutionAllowed).events(),
        );
        expect(result.outcome.hostData['path'], '/sdk/source.dart');
        if (supported) {
          expect(provider.calls, [(fixture.environmentId, '/sdk/source.dart')]);
          expect(result.outcome.hostData['text'], 'sdk');
        } else {
          expect(result.outcome.failureKind, ToolFailureKind.domain);
          expect(
            result.outcome.hostData['code'],
            environmentExternalFileReadUnavailableCode,
          );
        }
        expect(fixture.provider.fileEnvironmentIds, isEmpty);
        expect(fixture.provider.processEnvironmentIds, isEmpty);
      },
    );
  }

  test(
    'inactive plugin is absent and active plugin uses Session authority',
    () async {
      final ModelToolHostFixture fixture = await createModelToolHostFixture();
      addTearDown(fixture.lifecycle.close);
      final ExtensionRegistry extensions = ExtensionRegistry();

      expect(
        (await buildModelToolCatalogForSession(
          sessionId: fixture.sessionId,
          environmentRuntime: fixture.runtime,
          extensions: extensions,
        )).materialize().tools,
        isEmpty,
      );

      final ExtensionRegistration activation = const FilesystemToolsPlugin()
          .activate(extensions);
      addTearDown(activation.close);
      final ToolCatalog catalog = await buildModelToolCatalogForSession(
        sessionId: fixture.sessionId,
        environmentRuntime: fixture.runtime,
        extensions: extensions,
      );
      final MaterializedToolSet tools = catalog.materialize();
      final MaterializedTool tool = tools.byAlias('read_file')!;
      final MaterializedTool applyPatch = tools.byAlias('apply_patch')!;
      final MaterializedTool createFile = tools.byAlias('create_file')!;
      final MaterializedTool deleteFile = tools.byAlias('delete_file')!;
      final Object? properties =
          tool.modelDefinition.argumentsSchema['properties'];
      expect(properties, isA<Map<String, Object?>>());
      expect((properties! as Map<String, Object?>).keys, <String>[
        'path',
        'startLine',
        'lineCount',
      ]);
      final CanonicalToolArguments arguments = await tool.executable
          .validateAndNormalize(const <String, Object?>{'path': 'source.dart'});
      final ToolOutcome outcome =
          (await tool.executable
                      .execute(
                        arguments,
                        ToolExecutionContext(
                          runId: RunId('run-1'),
                          sessionId: fixture.sessionId,
                          toolInvocationId: 'tool-1',
                        ),
                      )
                      .single
                  as ToolExecutionTerminal)
              .outcome;

      expect(outcome.modelContent, contains('authorized source'));
      expect(fixture.provider.environmentIds, <EnvironmentId>[
        fixture.environmentId,
      ]);

      await activation.close();
      expect(
        tool.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        applyPatch.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        createFile.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        deleteFile.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        (await buildModelToolCatalogForSession(
          sessionId: fixture.sessionId,
          environmentRuntime: fixture.runtime,
          extensions: extensions,
        )).materialize().tools,
        isEmpty,
      );
    },
  );
}

final class _ExternalProvider extends ModelToolHostProvider
    implements EnvironmentExternalFileReadProvider {
  _ExternalProvider() : super(ProviderId('dev.adele.environment.host-test'));

  final calls = <(EnvironmentId, String)>[];

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    calls.add((environmentId, request.address.render()));
    return EnvironmentExternalTextFile(
      address: request.address,
      text: 'sdk',
      sizeBytes: 3,
      revision: 'external',
    );
  }
}
