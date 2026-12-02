@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/conservative_tool_policy_chat.dart';
import '../support/conservative_tool_policy_fixture.dart';

const _bound = Duration(seconds: 10);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PolicyArtifacts artifacts;
  late PolicyFixture fixture;
  setUpAll(() async {
    artifacts = await PolicyArtifacts.prepare(Directory.current.parent);
  });
  setUp(() async {
    fixture = await artifacts.createRuntime();
  });

  for (final failure in ['startup', 'termination']) {
    test(
      'expected stock $failure fails normal authorization even with Deny',
      () async {
        if (failure == 'startup') {
          fixture.runtime.plugins.configureSettingsLoader(
            (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
          );
          await fixture.runtime.plugins.start(
            installationRoot: artifacts.installations.path,
            dartaotruntimeExecutable: artifacts.aotRuntime,
            hostArtifactPath: artifacts.hostArtifact.path,
            // The actual stock entrypoint rejects arguments before advertising ready.
            startupArguments: const {
              policyPluginId: ['unsupported'],
            },
          );
          expect(fixture.runtime.plugins.state, ApplicationPluginState.ready);
          expect(
            fixture.runtime.plugins.backends.single.state,
            InstalledBackendState.failed,
          );
        } else {
          await fixture.start();
          final backend = fixture.runtime.plugins.backends.single;
          final terminated = fixture.runtime.plugins.changes.firstWhere(
            (_) => backend.state == InstalledBackendState.terminated,
          );
          await backend.connection!.close();
          await terminated.timeout(_bound);
        }
        expect(
          fixture.runtime.plugins.expectedToolAuthorizationPolicies,
          hasLength(1),
        );
        expect(
          fixture.runtime.extensions.discover(toolAuthorizationPolicies),
          isEmpty,
        );
        addTearDown(
          fixture.runtime.extensions
              .register(
                point: toolAuthorizationPolicies,
                id: ExtensionId('dev.adele.test.independent-deny'),
                value: ToolAuthorizationPolicyContribution(
                  evaluate: (_) => ToolAuthorizationDecision.deny,
                ),
              )
              .close,
        );
        fixture.tool.effects = policyEffects([ToolEffect.sourceMutation]);
        final (controller, runId) = await fixture.runChat();
        final outcome = controller.activityForRun(runId)!.tools.single.outcome!;
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.failureKind, ToolFailureKind.infrastructure);
        expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
        expect(controller.pendingApproval, isNull);
        expect(fixture.tool.executions, 0);
      },
    );
  }

  test(
    'expected stock and independent native policies compose normally',
    () async {
      await fixture.start();
      final invocation = await fixture.resolve();
      final input = ToolPolicyInput(
        invocation: invocation,
        effects: fixture.tool.effects,
        context: invocation.context,
      );
      for (final decision in ToolAuthorizationDecision.values) {
        var calls = 0;
        final registration = fixture.runtime.extensions.register(
          point: toolAuthorizationPolicies,
          id: ExtensionId('dev.adele.test.independent-policy'),
          value: ToolAuthorizationPolicyContribution(
            evaluate: (_) {
              calls++;
              return decision;
            },
          ),
        );
        addTearDown(registration.close);
        expect(await fixture.composer().evaluate(input), switch (decision) {
          ToolAuthorizationDecision.deny => ToolPolicyDecision.deny,
          ToolAuthorizationDecision.ask => ToolPolicyDecision.ask,
          _ => ToolPolicyDecision.allow,
        });
        expect(calls, 1);
        await registration.close();
      }
    },
  );

  final mixed = policyEffects([
    ToolEffect.sourceRead,
    ToolEffect.sourceMutation,
  ]);
  for (final (opinion, expected) in [
    (ToolAuthorizationDecision.ask, ToolPolicyDecision.ask),
    (ToolAuthorizationDecision.deny, ToolPolicyDecision.deny),
  ]) {
    test(
      'disabled stock does not bypass an independent ${opinion.name}',
      () async {
        await fixture.start(stock: StockPolicy.disabled);
        var calls = 0;
        addTearDown(
          fixture.runtime.extensions
              .register(
                point: toolAuthorizationPolicies,
                id: ExtensionId('dev.adele.test.independent-policy'),
                value: ToolAuthorizationPolicyContribution(
                  evaluate: (request) {
                    calls++;
                    expect(request.effects.effects, mixed.effects);
                    expect(request.sessionId, fixture.session.id);
                    return opinion;
                  },
                ),
              )
              .close,
        );
        await fixture.expectChatDecision(mixed, expected);
        expect(calls, 1);
      },
    );
  }

  test(
    'stock retirement invalidates unresolved composition without retargeting',
    () async {
      await fixture.start();
      final old = fixture.runtime.extensions
          .discover(toolAuthorizationPolicies)
          .single;
      final entered = Completer<void>();
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      final later = fixture.runtime.extensions.register(
        point: toolAuthorizationPolicies,
        id: ExtensionId('dev.adele.test.later-policy'),
        value: ToolAuthorizationPolicyContribution(
          evaluate: (_) async {
            if (!entered.isCompleted) entered.complete();
            await release.future;
            return ToolAuthorizationDecision.abstain;
          },
        ),
      );
      addTearDown(later.close);
      // The stock Deny must not hide an infrastructure failure.
      fixture.tool.effects = policyEffects(ToolEffect.values);
      final invocation = await fixture.resolve();
      Future<ToolPolicyGateResult> evaluate({
        ApplicationPluginBootstrap? plugins,
      }) => const ToolPolicyGate().evaluate(
        invocation: invocation,
        policy: fixture.composer(plugins: plugins),
        interruptionId: RunInterruptionId('retirement'),
      );
      final pending = expectLater(
        evaluate(),
        throwsA(
          isA<ToolPolicyEvaluationFailed>().having(
            (e) => e.cause,
            'cause',
            isA<StaleExtensionBinding>(),
          ),
        ),
      );
      // The actual AOT evaluation has completed, but its composed request has not.
      await entered.future.timeout(_bound);
      await fixture.runtime.plugins.close();
      expect(
        fixture.runtime.extensions
            .discover(toolAuthorizationPolicies)
            .map((e) => e.id.value),
        ['dev.adele.test.later-policy'],
      );
      expect(old.validate, throwsA(isA<StaleExtensionBinding>()));
      final replacement = ApplicationPluginBootstrap(
        fixture.runtime.registry,
        fixture.runtime.extensions,
      );
      addTearDown(replacement.close);
      // This uses normal bootstrap again, not a manually retargeted contribution.
      await fixture.start(bootstrap: replacement);
      final fresh = fixture.runtime.extensions
          .discover(toolAuthorizationPolicies)
          .singleWhere((binding) => binding.id.value == policyExtensionId);
      expect(fresh.isSameRegistration(old), isFalse);
      release.complete();
      await pending.timeout(_bound);
      // The retired authoritative snapshot cannot borrow a foreign installation,
      // even if its metadata, artifact, and Extension ID are identical.
      await expectLater(evaluate(), throwsA(isA<ToolPolicyEvaluationFailed>()));
      expect(await evaluate(plugins: replacement), isA<ToolExecutionDenied>());
      expect(fixture.tool.executions, 0);
    },
  );
}
