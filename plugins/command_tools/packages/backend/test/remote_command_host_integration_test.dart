@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/orchestration_test_lifecycle.dart';
import '../../../../../app/test/support/remote_tool_authority_fixture.dart';
import '../../../../../app/test/support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture([
    RemoteToolBackend.command,
  ], repository: Directory.current.parent.parent.parent.parent);
  setUpAll(remote.prepare);
  late RemoteToolFiles files;
  late RemoteToolFiles mutations;
  late RemoteToolContext context;
  late ToolExecutionContext execution;

  setUp(() async {
    await remote.startHost();
    files = RemoteToolFiles();
    mutations = RemoteToolFiles();
    context = RemoteToolContext(files, mutations);
    execution = ToolExecutionContext(
      sessionId: context.sessionId,
      runId: RunId('tool-run'),
      toolInvocationId: 'tool-invocation',
    );
  });

  Future<MaterializedToolSet> compose() async => (await ModelToolComposer(
    remote.extensions,
  ).materialize(context)).materialize();

  Future<PluginBackendActivation> startCommand() async {
    addTearDown(ChatStrategyPlugin().activate(remote.extensions).close);
    final topology = await OrchestrationTestLifecycle.create(
      remote.extensions,
      context.sessionId,
    );
    topology.createSession(chatStrategyId);
    addTearDown(topology.lifecycle.close);
    return remote.start(
      RemoteToolBackend.command,
      createInfrastructureServices: (connection) =>
          projectStorageServices(topology.lifecycle, connection),
    );
  }

  test(
    'Command AOT uses only captured process authority after approval without raw progress',
    () async {
      await startCommand();
      final tools = await compose();
      final captured = context.process;
      context.process = RemoteToolFiles();
      expect(context.requested, [
        AuthorizedEnvironmentProcessFacet,
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet,
      ]);
      final resolved =
          await const ToolInvocationResolver().resolve(
                invocationId: ToolInvocationId('process-invocation'),
                proposal: ProviderToolProposal(
                  providerCallId: 'process-call',
                  alias: 'run_command',
                  arguments: {
                    'program': 'git',
                    'arguments': ['diff', '--check'],
                  },
                ),
                tools: tools,
                runId: execution.runId,
                sessionId: execution.sessionId,
              )
              as ResolvedToolProposal;
      final required =
          await const ToolPolicyGate().evaluate(
                invocation: resolved.invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                interruptionId: RunInterruptionId('process-approval'),
              )
              as ToolApprovalRequired;
      expect(required.effects.effects, {ToolEffect.processExecution});
      expect(required.effects.uncertainty, EffectUncertainty.uncertain);
      expect(required.effects.targets.single.scope, isNull);
      expect(
        required.effects.targets.single.uri.toString(),
        'adele-environment:/tool-environment/',
      );
      expect(captured.processRequests, isEmpty);
      expect(files.reads, isEmpty);
      expect(mutations.mutations, isEmpty);
      final run = AgentRun(id: execution.runId, sessionId: execution.sessionId)
        ..start();
      run.interrupt(required.interruption);
      final allowed = const ToolPolicyGate().approve(
        run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: required.interruption.id,
            toolInvocationId: resolved.invocation.id,
            approved: true,
          ),
        ),
      );
      final events = run.startToolExecution(allowed).events();
      expect(captured.processRequests, isEmpty);
      final observed = await collectToolExecution(events);
      expect(observed.progress, isEmpty);
      expect(observed.outcome.hostData['captureState'], 'complete');
      expect(observed.outcome.disposition, ToolOutcomeDisposition.success);
      expect(observed.outcome.hostData['exitCode'], 7);
      expect(observed.outcome.hostData['environmentId'], 'tool-environment');
      expect(captured.processRequests.single.arguments, ['diff', '--check']);
      expect(context.process.processRequests, isEmpty);
      expect(context.requested, [
        AuthorizedEnvironmentProcessFacet,
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet,
      ]);
      captured.bindingFailure = const AuthorizedEnvironmentBindingStale(
        'Retired process',
      );
      expect(
        tools.byAlias('run_command')!.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        tools.byAlias('search_command_output')!.executable.validateBinding,
        returnsNormally,
      );
    },
  );

  for (final cleanupMode in ['hangs', 'throws', 'fails asynchronously']) {
    test(
      'Command generated process failure settles when producer cleanup $cleanupMode',
      () async {
        final connection = (await startCommand()).connection;
        final started = Completer<void>();
        final cleanup = Completer<void>();
        var cancellations = 0;
        final source = StreamController<EnvironmentProcessEvent>(
          sync: true,
          onListen: started.complete,
          onCancel: () {
            cancellations++;
            if (cleanupMode == 'throws') {
              throw StateError('private cleanup failure');
            }
            if (cleanupMode == 'fails asynchronously') {
              return Future<void>.error(StateError('private cleanup failure'));
            }
            return cleanup.future;
          },
        );
        addTearDown(() async {
          if (!cleanup.isCompleted) cleanup.complete();
          await source.close();
        });
        context.process.processStream = source.stream;
        final tool = (await compose()).byAlias('run_command')!.executable;
        final arguments = await tool.validateAndNormalize({'program': 'fails'});
        final pending = collectToolExecution(
          tool.execute(arguments, execution),
        );
        await started.future.timeout(remoteToolBound);
        source.addError(
          const EnvironmentFailure(
            code: 'process_failed',
            message: 'Primary failure.',
            details: {'evidence': 'preserved'},
          ),
        );
        final observed = await pending.timeout(remoteToolBound);
        expect(observed.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(observed.outcome.failureKind, ToolFailureKind.domain);
        expect(observed.outcome.effectCertainty, EffectCertainty.uncertain);
        expect(observed.outcome.hostData['code'], 'process_failed');
        expect(observed.outcome.hostData['message'], 'Primary failure.');
        expect(observed.outcome.hostData['details'], {'evidence': 'preserved'});
        expect(
          observed.outcome.hostDiagnostic,
          isNot(contains('cleanup failure')),
        );
        expect(cancellations, 1);
        expect(cleanup.isCompleted, isFalse);
        expect(connection.isClosed, isFalse);
        expect(tool.validateBinding, returnsNormally);
        // A fresh operation settles on the same connection while old cleanup hangs.
        context.process.processStream = null;
        final next = await collectToolExecution(
          tool.execute(
            arguments,
            ToolExecutionContext(
              runId: execution.runId,
              sessionId: execution.sessionId,
              toolInvocationId: 'next-tool-invocation',
            ),
          ),
        ).timeout(remoteToolBound);
        expect(next.outcome.disposition, ToolOutcomeDisposition.success);
        expect(context.process.processRequests, hasLength(2));
        expect(cancellations, 1);
      },
    );
  }

  for (final retire in [false, true]) {
    test(
      'Command ${retire ? 'retirement' : 'consumer cancellation'} cancels an idle process facet',
      () async {
        final activation = await startCommand();
        final started = Completer<void>();
        final cancelled = Completer<void>();
        final source = StreamController<EnvironmentProcessEvent>(
          sync: true,
          onListen: started.complete,
          onCancel: cancelled.complete,
        );
        addTearDown(source.close);
        context.process.processStream = source.stream;
        final tool = (await compose()).byAlias('run_command')!.executable;
        final arguments = await tool.validateAndNormalize({'program': 'idle'});
        final errors = <Object>[];
        final done = Completer<void>();
        final subscription = tool
            .execute(arguments, execution)
            .listen(
              (_) => fail('Idle process must not emit output.'),
              onError: errors.add,
              onDone: done.complete,
            );
        addTearDown(subscription.cancel);
        await started.future.timeout(remoteToolBound);
        if (retire) {
          await activation.retire().timeout(remoteToolBound);
          await done.future.timeout(remoteToolBound);
          expect(errors, [isA<StaleToolBindingException>()]);
        } else {
          await subscription.cancel().timeout(remoteToolBound);
          expect(errors, isEmpty);
        }
        await cancelled.future.timeout(remoteToolBound);
        expect(context.process.processRequests, hasLength(1));
      },
    );
  }
}
