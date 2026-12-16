import 'package:agent_kernel/agent_kernel.dart';
import 'package:command_tools_contract/command_tools_contract.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/native_tool_effects.dart';

void main() {
  final activate = const CommandToolsPlugin().activate;
  registerNativeToolEffects(activate, const {
    'run_command': (
      ToolEffect.processExecution,
      {
        'program': 'git',
        'arguments': ['diff', '--check'],
      },
    ),
  });

  test(
    'retained output inspection describes its target without reading output',
    () async {
      final fixture = await NativeToolEffectsFixture.create(activate);
      fixture.catalog.register(
        searchCommandOutputToolRegistration(
          CommandOutputSearch(_UnreadCommandOutput()),
        ),
      );
      final invocation = await fixture.resolve('search_command_output', {
        'runId': 'earlier-run',
        'toolInvocationId': 'earlier-invocation',
        'pattern': 'diagnostic',
      });
      final effects = await invocation.tool.executable.describe(
        invocation.arguments,
        invocation.context,
      );
      expect(effects.effects, {ToolEffect.resourceInspection});
      expect(effects.uncertainty, EffectUncertainty.none);
      expect(effects.targets.single.scope, isNull);
      expect(effects.targets.single.uri.toString(), contains('earlier-run'));
      expect(
        effects.targets.single.uri.toString(),
        contains('earlier-invocation'),
      );
      expect(effects.targets.single.uri.scheme, isNot('adele-environment'));
    },
  );
}

final class _UnreadCommandOutput implements CommandOutputService {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Policy description must not read command output.');
}
