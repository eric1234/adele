import 'package:agent_kernel/agent_kernel.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/remote_search_fixture.dart';

void main() {
  test(
    'gate retains both native file reads without starting searches',
    () async {
      final context = await SearchContext.create();
      final extensions = context.fixture.extensions;
      addTearDown(const SearchToolsPlugin().activate(extensions).close);
      final tools = await context.compose(extensions);
      final environment = context.fixture.environmentId.value;
      for (final (alias, path, target) in [
        ('search', null, 'content/workspace/'),
        ('search', './src//', 'content/workspace/src'),
        ('glob', null, 'discovery/workspace/'),
        ('glob', './~/src', 'discovery/workspace/~/src'),
      ]) {
        final invocation = await resolveSearch(tools, context.sessionId, {
          'pattern': alias == 'search' ? 'needle' : '**/*.dart',
          'path': ?path,
        }, alias: alias);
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
          'adele-search:/environment:$environment/$target',
        );
        final interruption = (result as ToolApprovalRequired).interruption;
        expect(interruption.id, RunInterruptionId('approval-$alias'));
        expect(interruption.invocation, same(invocation));
        expect(interruption.effects, same(result.effects));
      }
      expect(context.provider.descriptions, [context.fixture.environmentId]);
      expect(context.provider.requests, isEmpty);
    },
  );
}
