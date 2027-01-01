@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_tool_authorization.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/conservative_tool_policy_fixture.dart';

void main() {
  late PolicyArtifacts artifacts;
  late PolicyFixture fixture;
  setUpAll(() async {
    artifacts = await PolicyArtifacts.prepare(
      Directory.current.parent.parent.parent.parent,
    );
  });
  setUp(() async {
    fixture = await artifacts.createRuntime();
  });

  test(
    'prepared AOT policy decides all 64 effect and uncertainty combinations',
    () async {
      await fixture.start();
      final binding = fixture.runtime.extensions
          .discover(toolAuthorizationPolicies)
          .single;
      final invocation = await fixture.resolve();
      final totals = <String, int>{};
      expect(ToolEffect.values, hasLength(5));
      expect(EffectUncertainty.values, hasLength(2));
      for (var mask = 0; mask < 1 << ToolEffect.values.length; mask++) {
        for (final uncertainty in EffectUncertainty.values) {
          final effects = policyEffects([
            for (final effect in ToolEffect.values)
              if (mask & (1 << effect.index) != 0) effect,
          ], uncertainty);
          final input = ToolPolicyInput(
            invocation: invocation,
            effects: effects,
            context: invocation.context,
          );
          final expected = switch (effects.effects.toList()) {
            [ToolEffect.fileRead || ToolEffect.resourceInspection]
                when uncertainty == EffectUncertainty.none =>
              ToolPolicyDecision.allow,
            [ToolEffect.fileMutation]
                when uncertainty == EffectUncertainty.none =>
              ToolPolicyDecision.ask,
            [
              ToolEffect.processExecution ||
                  ToolEffect.externalServiceInvocation,
            ] =>
              ToolPolicyDecision.ask,
            _ => ToolPolicyDecision.deny,
          };
          // Compare the actual remote opinion, not a restrictive composed result
          // that could hide a too-permissive stock implementation (or Abstain).
          final actual = await binding.value.evaluate(
            ToolAuthorizationRequest(
              toolId: invocation.toolId,
              canonicalArguments: invocation.canonicalArguments,
              effects: effects,
              runId: policyRunId,
              sessionId: fixture.session.id,
              projectId: fixture.runtime.store
                  .task(fixture.session.taskId)!
                  .projectId,
              toolInvocationId: invocation.id,
            ),
          );
          expect(
            actual.name,
            expected.name,
            reason: 'mask=$mask ${uncertainty.name}',
          );
          expect(await fixture.composer().evaluate(input), expected);
          totals.update(actual.name, (n) => n + 1, ifAbsent: () => 1);
        }
      }
      expect(totals, {'allow': 2, 'ask': 5, 'deny': 57});
      expect(fixture.tool.executions, 0);
      expect(fixture.channels.environmentRequests, 1); // Product setup only.
      expect(fixture.channels.modelRequests, isEmpty);
    },
  );

  test(
    'stock generated service distinguishes scopes and rejects invalid input',
    () async {
      final plugins = await fixture.start();
      final connection = plugins.backends.single.connection!;
      final channel = connection.channelFor(
        connection.defaultConfigurationContext,
        remoteToolAuthorizationPolicyServiceId,
      );
      final invocation = await fixture.resolve();
      final original = fixture.tool.effects;
      final uri = original.targets.single.uri;
      RemoteToolAuthorizationRequest read(FileSystemScope scope) =>
          RemoteToolAuthorizationRequest.fromLocal(
            ToolAuthorizationRequest(
              toolId: invocation.toolId,
              canonicalArguments: invocation.canonicalArguments,
              effects: EffectDescription(
                effects: original.effects,
                targets: [
                  ...original.targets,
                  EffectTarget(uri: uri, scope: scope),
                ],
                summary: original.summary,
              ),
              runId: policyRunId,
              sessionId: fixture.session.id,
              projectId: fixture.runtime.store
                  .task(fixture.session.taskId)!
                  .projectId,
              toolInvocationId: invocation.id,
            ),
          );
      final request = read(FileSystemScope.workspace);
      final client = RemoteToolAuthorizationPolicyServiceClient(channel);
      await expectLater(
        client.evaluate('unknown', request),
        throwsA(
          isA<PluginRemoteFailure>().having(
            (e) => e.code,
            'code',
            'internal_error',
          ),
        ),
      );
      for (final effects in <Map<String, Object?>>[
        {},
        for (final target in [
          {'uri': uri.toString()},
          {'uri': uri.toString(), 'scope': null},
          {'uri': uri.toString(), 'scope': 'unknown'},
        ])
          {
            ...request.effects,
            'targets': [target],
          },
      ]) {
        await expectLater(
          channel.request(remoteToolAuthorizationPolicyServiceEvaluateId, {
            'routeId': 'conservative',
            'request': {
              'toolId': request.toolId,
              'canonicalArguments': request.canonicalArguments,
              'effects': effects,
              'runId': request.runId,
              'sessionId': request.sessionId,
              'projectId': request.projectId,
              'toolInvocationId': request.toolInvocationId,
            },
          }),
          throwsA(
            isA<PluginRemoteFailure>().having(
              (e) => e.code,
              'code',
              'invalid_request',
            ),
          ),
        );
      }
      expect(
        await client.evaluate('conservative', request),
        RemoteToolAuthorizationDecision.allow,
      );
      expect(
        await client.evaluate('conservative', read(FileSystemScope.external)),
        RemoteToolAuthorizationDecision.ask,
      );
      expect(fixture.tool.executions, 0);
    },
  );
}
