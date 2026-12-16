import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/remote_search_fixture.dart';

void main() {
  test(
    'gate retains both native file reads without starting searches',
    () async {
      final extensions = ExtensionRegistry();
      addTearDown(const SearchToolsPlugin().activate(extensions).close);
      final context = await SearchContext.create();
      final tools = (await ModelToolComposer(
        extensions,
      ).materialize(context)).materialize();
      final environment = context.fixture.environmentId.value;
      for (final (alias, arguments, target) in [
        ('search', {'pattern': 'needle'}, '/'),
        ('search', {'pattern': 'needle', 'path': './src//'}, '/src'),
        ('glob', {'pattern': '**/*.dart'}, ''),
      ]) {
        final invocation = await resolveSearch(
          tools,
          context.sessionId,
          arguments,
          alias: alias,
        );
        final result = await const ToolPolicyGate().evaluate(
          invocation: invocation,
          policy: const FixedToolPolicy(ToolPolicyDecision.ask),
          interruptionId: RunInterruptionId('approval-$alias'),
        );
        expect(result.effects.effects, {ToolEffect.fileRead});
        expect(result.effects.uncertainty, EffectUncertainty.none);
        expect(result.effects.targets.single.scope, FileSystemScope.workspace);
        expect(
          result.effects.targets.single.uri.toString(),
          'adele-environment:/$environment$target',
        );
        final interruption = (result as ToolApprovalRequired).interruption;
        expect(interruption.id, RunInterruptionId('approval-$alias'));
        expect(interruption.invocation, same(invocation));
        expect(interruption.effects, same(result.effects));
      }
      expect(context.requested, [
        AuthorizedEnvironmentSearchDescriptionFacet,
        AuthorizedEnvironmentSearchFacet,
      ]);
      expect(context.provider.descriptions, [context.fixture.environmentId]);
      expect(context.provider.requests, isEmpty);
    },
  );
}
