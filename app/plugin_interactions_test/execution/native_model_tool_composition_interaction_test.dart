import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

import '../../test/support/model_tool_host_fixture.dart';

void main() {
  test('stock tool plugins activate and compose independently', () async {
    final ModelToolHostFixture fixture = await createModelToolHostFixture();
    final ExtensionRegistry extensions = ExtensionRegistry();

    Future<Set<String>> aliases() async =>
        (await buildModelToolCatalogForSession(
              sessionId: fixture.sessionId,
              environmentRuntime: fixture.runtime,
              extensions: extensions,
            ))
            .materialize()
            .tools
            .map((tool) => tool.modelDefinition.alias)
            .toSet();

    expect(await aliases(), isEmpty);
    final ExtensionRegistration filesystem = const FilesystemToolsPlugin()
        .activate(extensions);
    addTearDown(filesystem.close);
    expect(await aliases(), <String>{
      'read_file',
      'apply_patch',
      'create_file',
      'delete_file',
    });
    await filesystem.close();

    final ExtensionRegistration search = const SearchToolsPlugin().activate(
      extensions,
    );
    addTearDown(search.close);
    expect(await aliases(), <String>{'search', 'glob'});
    await search.close();

    final ExtensionRegistration command = const CommandToolsPlugin().activate(
      extensions,
    );
    addTearDown(command.close);
    expect(await aliases(), <String>{'run_command'});
    final ExtensionRegistration bothFilesystem = const FilesystemToolsPlugin()
        .activate(extensions);
    addTearDown(bothFilesystem.close);
    expect(await aliases(), <String>{
      'run_command',
      'read_file',
      'apply_patch',
      'create_file',
      'delete_file',
    });
    await command.close();
    await bothFilesystem.close();
  });
}
