import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../packages/plugin_runtime/lib/plugin_runtime.dart';
import 'support/desktop_launcher_fixture.dart';
import 'support/desktop_launcher_inputs.dart';

void main() {
  late DesktopLauncherFixture fixture;
  setUp(() async {
    fixture = await DesktopLauncherFixture.create();
  });

  test('a warm cache cannot admit an unpinned SDK', () async {
    await fixture.prepare();
    final retained = fixture.retainedFiles();
    fixture.commands.deleteSync();
    fixture.launchArguments.deleteSync();
    final version = jsonDecode(fixture.sdkVersion.readAsStringSync()) as Map;
    version['engineRevision'] = 'wrong-engine';
    fixture.sdkVersion.writeAsStringSync(jsonEncode(version));
    final result = await fixture.invoke(['build', 'linux']);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('engineRevision: expected'));
    expect(result.stderr, contains('found wrong-engine'));
    expect(fixture.commands.readAsLinesSync(), ['inspect-sdk']);
    expect(fixture.launchArguments.existsSync(), isFalse);
    fixture.expectRetained(retained);
  });

  for (final toolchain in [
    'dart',
    'dartaotruntime',
    'machine',
    'cc',
    'dart-compiler',
    'flutter-compiler',
    'platform',
    'platform-product',
    'platform-jit',
  ]) {
    test(
      '$toolchain identity changes invalidate matching cached artifacts',
      () async {
        await fixture.prepare();
        final retained = fixture.retainedFiles();
        if (toolchain == 'machine') {
          final version =
              jsonDecode(fixture.sdkVersion.readAsStringSync())
                  as Map<String, dynamic>;
          version['devToolsVersion'] = '2.52.0';
          fixture.sdkVersion.writeAsStringSync(jsonEncode(version));
        } else {
          final executable = File(switch (toolchain) {
            'cc' => '${fixture.root.path}/bin/cc',
            'dart-compiler' =>
              '${fixture.sdkBin.path}/snapshots/gen_kernel_aot.dart.snapshot',
            'flutter-compiler' =>
              '${fixture.root.path}/flutter sdk/bin/cache/artifacts/engine/linux-x64/frontend_server_aot.dart.snapshot',
            'platform' =>
              '${fixture.sdkBin.parent.path}/lib/_internal/vm_platform_strong.dill',
            'platform-product' =>
              '${fixture.sdkBin.parent.path}/lib/_internal/vm_platform_product.dill',
            'platform-jit' =>
              '${fixture.sdkBin.parent.path}/lib/_internal/vm_platform.dill',
            _ => '${fixture.sdkBin.path}/$toolchain',
          });
          executable.writeAsStringSync(
            '\n# toolchain revision 2\n',
            mode: FileMode.append,
          );
        }
        await fixture.prepare();
        expect(
          fixture.compilations(),
          unorderedEquals(
            toolchain == 'cc'
                ? ['git-pty-helper']
                : [...backendEntrypoints, ...frontendCompilations.values],
          ),
        );
        expect(fixture.toolCompilations(), switch (toolchain) {
          'cc' => isEmpty,
          'flutter-compiler' => [workerEntrypoint],
          _ => toolStages.values,
        });
        fixture.expectRetained(retained);
      },
    );
  }

  test(
    'legacy OpenAI environment changes do not invalidate any desktop output',
    () async {
      final before = await fixture.prepare();
      final retained = fixture.retainedFiles();
      fixture.environment.addAll({
        'ADELE_OPENAI_CHATGPT_CREDENTIAL_FILE':
            '${fixture.root.path}/credential-reference.json',
        'ADELE_OPENAI_CHATGPT_CLIENT_ID': 'different-public-client',
        'ADELE_OPENAI_CHATGPT_MODEL': 'not-a-build-input',
        'OPENAI_API_KEY': 'not-a-startup-input',
      });
      expect(await fixture.prepare(), before);
      expect(fixture.compilations(), isEmpty);
      expect(fixture.toolCompilations(), isEmpty);
      fixture.expectRetained(retained);
    },
  );

  for (final metadata in [
    'settings',
    'policy-settings',
    'records',
    'agent-records',
    'model-presets',
    'descriptors',
  ]) {
    test(
      '$metadata changes republish metadata without plugin compilation',
      () async {
        final before = await fixture.prepare();
        final retained = fixture.retainedFiles();
        final file = File(
          '${fixture.root.path}/${switch (metadata) {
            'settings' => 'plugins/source_editor/settings.schema.json',
            'policy-settings' => 'plugins/conservative_tool_policy/settings.schema.json',
            'records' => 'plugins/openai/records.schema.json',
            'agent-records' => 'plugins/agent_configuration/records.schema.json',
            'model-presets' => modelPresetSchema,
            _ => 'tools/stock_frontend_descriptors.dart',
          }}',
        );
        file.writeAsStringSync(
          file.readAsStringSync().replaceFirst(switch (metadata) {
            'settings' => 'Enable Code Folding',
            'policy-settings' => 'Enable Conservative Tool Authorization',
            'records' => 'OpenAI API',
            'agent-records' => 'When to Use',
            'model-presets' => 'Reasoning Effort',
            _ => 'Open Source...',
          }, 'Revised metadata label'),
        );
        final after = await fixture.prepare();
        expect(fixture.compilations(), isEmpty);
        expect(
          fixture.toolCompilations(),
          metadata == 'descriptors' ? [workerEntrypoint] : isEmpty,
        );
        expect(
          after['ADELE_PLUGIN_INSTALLATION_ROOT'],
          isNot(before['ADELE_PLUGIN_INSTALLATION_ROOT']),
        );
        final catalog = await PreparedPluginCatalog.discover(
          after['ADELE_PLUGIN_INSTALLATION_ROOT']!,
        );
        expect(catalog.issues, isEmpty);
        final content = Directory(after['ADELE_PLUGIN_INSTALLATION_ROOT']!)
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.json'))
            .map((file) => file.readAsStringSync())
            .join();
        expect(content, contains('Revised metadata label'));
        fixture.expectRetained(retained);
      },
    );
  }
}
