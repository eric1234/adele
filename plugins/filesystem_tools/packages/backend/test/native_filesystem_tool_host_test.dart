import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/model_tool_host_fixture.dart';
import '../../../../../app/test/support/native_tool_effects.dart';

void main() {
  registerNativeToolEffects(const FilesystemToolsPlugin().activate, const {
    'read_file': (ToolEffect.sourceRead, {'relativePath': 'source.dart'}),
    'apply_patch': (
      ToolEffect.sourceMutation,
      {
        'relativePath': 'source.dart',
        'expectedRevision': 'observed-revision',
        'edits': [
          {'search': 'before', 'replace': 'after'},
        ],
      },
    ),
    'create_file': (
      ToolEffect.sourceMutation,
      {'relativePath': 'new.dart', 'content': 'new source'},
    ),
    'delete_file': (
      ToolEffect.sourceMutation,
      {'relativePath': 'source.dart', 'expectedRevision': 'observed-revision'},
    ),
  });

  test(
    'inactive plugin is absent and active plugin uses Session authority',
    () async {
      final ModelToolHostFixture fixture = await createModelToolHostFixture();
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
        'relativePath',
        'startLine',
        'lineCount',
      ]);
      final CanonicalToolArguments arguments = await tool.executable
          .validateAndNormalize(const <String, Object?>{
            'relativePath': 'source.dart',
          });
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
