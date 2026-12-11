import 'dart:async';

import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/hosted_chat_batch_fixture.dart';

void main() {
  test('three proposals drain sequentially from one tool generation', () async {
    final HostedChatBatchFixture fixture =
        await HostedChatBatchFixture.create();
    fixture.executable.beforeTerminal = (int step) async {
      // A catalog change must only affect the next model turn.
      if (step == 1) fixture.removeTools();
    };

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.completed);
    expect(fixture.model.requests, hasLength(2));
    expect(fixture.model.completedAtInvocation, <List<int>>[
      <int>[],
      <int>[1, 2, 3],
    ]);
    expect(fixture.executable.timeline, <String>[
      'start-1',
      'complete-1',
      'start-2',
      'complete-2',
      'start-3',
      'complete-3',
    ]);
    final List<ToolInvocation> invocations = fixture.events
        .whereType<ToolInvocationPrepared>()
        .map((ToolInvocationPrepared event) => event.invocation)
        .toList();
    expect(
      invocations.map((ToolInvocation invocation) => invocation.id.value),
      <String>['batch-run-tool-1', 'batch-run-tool-2', 'batch-run-tool-3'],
    );
    for (final ToolInvocation invocation in invocations) {
      expect(
        invocation.tool,
        same(
          fixture.model.requests.first.tools.byAlias(invocation.proposal.alias),
        ),
      );
    }
    expect(fixture.model.requests.last.tools.tools, isEmpty);
    expect(fixture.strategy.lastToolInvocation, same(invocations.last));
    expect(
      fixture.strategy.lastToolOutcome,
      same(fixture.outcomes.last.outcome),
    );
    expect(
      fixture.outcomes.map(
        (SemanticToolOutcomeInput item) => item.providerCallId,
      ),
      <String>['call-1', 'call-2', 'call-3'],
    );
    expect(
      fixture.outcomes.map(
        (SemanticToolOutcomeInput item) => item.outcome.modelContent,
      ),
      <String>['Handled 1.', 'Handled 2.', 'Handled 3.'],
    );

    final List<SemanticModelInputItem> replay =
        fixture.model.requests.last.input;
    expect(replay, hasLength(10)); // User, six output items, three outcomes.
    for (int index = 0; index < fixture.model.output.length; index++) {
      final SemanticModelInputItem input = replay[index + 1];
      switch (fixture.model.output[index]) {
        case ModelNativeOutput(
          :final providerItemId,
          :final providerNativeMetadata,
        ):
          expect(
            input,
            isA<SemanticNativeInput>()
                .having(
                  (SemanticNativeInput item) => item.providerItemId,
                  'item ID',
                  providerItemId,
                )
                .having(
                  (SemanticNativeInput item) => item.providerNativeMetadata,
                  'native metadata',
                  same(providerNativeMetadata),
                ),
          );
        case ModelTextOutput(
          :final content,
          :final providerItemId,
          :final providerNativeMetadata,
        ):
          expect(
            input,
            isA<SemanticMessageInput>()
                .having(
                  (SemanticMessageInput item) => item.content,
                  'content',
                  content,
                )
                .having(
                  (SemanticMessageInput item) => item.providerItemId,
                  'item ID',
                  providerItemId,
                )
                .having(
                  (SemanticMessageInput item) => item.providerNativeMetadata,
                  'native metadata',
                  same(providerNativeMetadata),
                ),
          );
        case ModelToolProposalOutput(
          :final proposal,
          :final providerItemId,
          :final providerNativeMetadata,
        ):
          expect(
            input,
            isA<SemanticToolProposalInput>()
                .having(
                  (SemanticToolProposalInput item) => item.proposal,
                  'proposal',
                  same(proposal),
                )
                .having(
                  (SemanticToolProposalInput item) => item.providerItemId,
                  'item ID',
                  providerItemId,
                )
                .having(
                  (SemanticToolProposalInput item) =>
                      item.providerNativeMetadata,
                  'native metadata',
                  same(providerNativeMetadata),
                ),
          );
      }
    }
    final List<ExecutionEvent> events = fixture.events.toList();
    expect(events.whereType<ModelInvocationStarted>(), hasLength(2));
    expect(
      events
          .whereType<ModelOutputObserved>()
          .take(6)
          .map((ModelOutputObserved event) => event.invocationId),
      everyElement(fixture.model.requests.first.invocationId),
    );
    final int firstPrepared = events.indexWhere(
      (ExecutionEvent event) => event is ToolInvocationPrepared,
    );
    expect(
      events.take(firstPrepared).whereType<ModelOutputObserved>(),
      hasLength(6),
    );
    expect(
      events
          .skip(firstPrepared)
          .map((ExecutionEvent event) => event.runtimeType),
      <Type>[
        ToolInvocationPrepared,
        ToolPolicyEvaluated,
        ToolExecutionStarted,
        ToolExecutionCompleted,
        ToolInvocationPrepared,
        ToolPolicyEvaluated,
        ToolExecutionStarted,
        ToolExecutionCompleted,
        ToolInvocationPrepared,
        ToolPolicyEvaluated,
        ToolExecutionStarted,
        ToolExecutionCompleted,
        ModelInvocationStarted,
        ModelOutputObserved,
        ModelInvocationSettled,
        RunCompleted,
      ],
    );
    expect(fixture.session.snapshot().entries.last.content, 'Complete.');
  });

  test(
    'a later proposal cannot start until prior execution completes',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create();
      final Completer<void> started = Completer<void>();
      final Completer<void> release = Completer<void>();
      fixture.executable.beforeTerminal = (int step) async {
        if (step == 1) {
          started.complete();
          await release.future;
        } else {
          expect(
            fixture.executable.completed,
            List<int>.generate(step - 1, (int index) => index + 1),
          );
        }
      };

      final Future<void> running = fixture.strategy.start();
      await started.future;
      expect(fixture.executable.timeline, <String>['start-1']);
      expect(fixture.events.whereType<ToolInvocationPrepared>(), hasLength(1));
      expect(fixture.model.requests, hasLength(1));
      release.complete();
      await running;

      expect(fixture.executable.completed, <int>[1, 2, 3]);
      expect(fixture.model.requests, hasLength(2));
    },
  );

  for (final bool unknownAlias in <bool>[true, false]) {
    test(
      'batch continues after ${unknownAlias ? 'unknown alias' : 'invalid arguments'}',
      () async {
        final HostedChatBatchFixture fixture =
            await HostedChatBatchFixture.create(
              invalidSecondProposal: true,
              unknownAlias: unknownAlias,
            );

        await fixture.strategy.start();

        expect(fixture.run.state, RunState.completed);
        expect(fixture.executable.completed, <int>[1, 3]);
        expect(fixture.model.requests, hasLength(2));
        final List<SemanticModelInputItem> results = fixture
            .model
            .requests
            .last
            .input
            .skip(7)
            .toList();
        expect(
          results.map((SemanticModelInputItem item) => item.runtimeType),
          <Type>[
            SemanticToolOutcomeInput,
            SemanticToolProposalFailureInput,
            SemanticToolOutcomeInput,
          ],
        );
        final RunActivitySnapshot activity = fixture.strategy.activity.snapshot;
        final RejectedToolProposalActivity rejected =
            activity.rejectedProposals.single;
        final ModelOutputActivity origin = activity.models.first.outputs
            .singleWhere(
              (o) =>
                  o.item is ModelToolProposalOutput &&
                  (o.item as ModelToolProposalOutput).proposal.providerCallId ==
                      'call-2',
            );
        expect(rejected.modelInvocationId, same(activity.models.first.id));
        expect(rejected.proposalSequence, origin.sequence);
        expect(
          rejected.proposal,
          same((origin.item as ModelToolProposalOutput).proposal),
        );
        expect(
          rejected.kind,
          unknownAlias
              ? ToolProposalFailureKind.unknownAlias
              : ToolProposalFailureKind.invalidArguments,
        );
        expect(rejected.message, isNotEmpty);
        expect(activity.tools, hasLength(2));
        expect(activity.tools.map((t) => t.providerCallId), [
          'call-1',
          'call-3',
        ]);
        expect(() => (rejected as dynamic).cause, throwsNoSuchMethodError);
        final ToolProposalFailure failure =
            (results[1] as SemanticToolProposalFailureInput).failure;
        expect(failure.providerCallId, 'call-2');
        expect(
          failure.kind,
          unknownAlias
              ? ToolProposalFailureKind.unknownAlias
              : ToolProposalFailureKind.invalidArguments,
        );
        expect(
          fixture.outcomes.map(
            (SemanticToolOutcomeInput item) => item.providerCallId,
          ),
          <String>['call-1', 'call-3'],
        );
        expect(
          fixture.events.whereType<ToolInvocationPrepared>().map(
            (ToolInvocationPrepared event) => event.invocation.id.value,
          ),
          <String>['batch-run-tool-1', 'batch-run-tool-3'],
        );
      },
    );
  }

  test('normal tool failure does not abort later proposals', () async {
    final HostedChatBatchFixture fixture = await HostedChatBatchFixture.create(
      failedStep: 1,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.completed);
    expect(fixture.executable.completed, <int>[1, 2, 3]);
    expect(fixture.model.completedAtInvocation.last, <int>[1, 2, 3]);
    expect(
      fixture.outcomes.map(
        (SemanticToolOutcomeInput item) => item.outcome.disposition,
      ),
      <ToolOutcomeDisposition>[
        ToolOutcomeDisposition.failure,
        ToolOutcomeDisposition.success,
        ToolOutcomeDisposition.success,
      ],
    );
    expect(fixture.outcomes.first.outcome.failureKind, ToolFailureKind.domain);
    expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
  });

  test(
    'policy denial records a result and continues the ordered batch',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(
            decisions: <int, ToolPolicyDecision>{2: ToolPolicyDecision.deny},
          );

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.completed, <int>[1, 3]);
      expect(fixture.model.requests, hasLength(2));
      expect(fixture.outcomes[1].providerCallId, 'call-2');
      expect(
        fixture.outcomes[1].outcome.disposition,
        ToolOutcomeDisposition.policyDenied,
      );
      expect(fixture.events.whereType<ToolInvocationCompleted>(), hasLength(1));
      expect(fixture.events.whereType<RunInterrupted>(), isEmpty);
    },
  );

  for (final bool approved in <bool>[true, false]) {
    test(
      '${approved ? 'approval' : 'rejection'} resumes remaining proposals before continuation',
      () async {
        final HostedChatBatchFixture fixture =
            await HostedChatBatchFixture.create(
              decisions: <int, ToolPolicyDecision>{2: ToolPolicyDecision.ask},
            );

        await fixture.strategy.start();

        expect(fixture.run.state, RunState.waiting);
        expect(fixture.executable.completed, <int>[1]);
        expect(
          fixture.events.whereType<ToolInvocationPrepared>(),
          hasLength(2),
        );
        expect(fixture.events.whereType<ToolPolicyEvaluated>(), hasLength(2));
        expect(fixture.model.requests, hasLength(1));
        fixture.removeTools();
        await fixture.resolveApproval(approved);

        expect(fixture.run.state, RunState.completed);
        expect(
          fixture.executable.completed,
          approved ? <int>[1, 2, 3] : <int>[1, 3],
        );
        expect(fixture.model.requests, hasLength(2));
        expect(
          fixture.model.completedAtInvocation.last,
          fixture.executable.completed,
        );
        expect(
          fixture.outcomes.map(
            (SemanticToolOutcomeInput item) => item.providerCallId,
          ),
          <String>['call-1', 'call-2', 'call-3'],
        );
        expect(
          fixture.outcomes[1].outcome.disposition,
          approved
              ? ToolOutcomeDisposition.success
              : ToolOutcomeDisposition.userRejected,
        );
        expect(
          fixture.events
              .whereType<ToolInvocationPrepared>()
              .last
              .invocation
              .tool,
          same(fixture.model.requests.first.tools.byAlias('step_3')),
        );
        expect(
          fixture.events.whereType<RunInterruptionResolved>(),
          hasLength(1),
        );
        expect(
          fixture.strategy.lastToolInvocation?.proposal.providerCallId,
          'call-3',
        );
        final ToolInvocationActivity activity =
            fixture.strategy.activity.snapshot.tools[1];
        expect(
          activity.changes
              .where((c) => c.kind == ToolActivityKind.approvalResolved)
              .single
              .approved,
          approved,
        );
        expect(
          activity.changes.where(
            (c) => c.kind == ToolActivityKind.executionStarted,
          ),
          hasLength(approved ? 1 : 0),
        );
        expect(
          activity.outcome!.disposition,
          approved
              ? ToolOutcomeDisposition.success
              : ToolOutcomeDisposition.userRejected,
        );
      },
    );
  }

  test('approval of one proposal does not approve a later proposal', () async {
    final HostedChatBatchFixture fixture = await HostedChatBatchFixture.create(
      decisions: <int, ToolPolicyDecision>{
        2: ToolPolicyDecision.ask,
        3: ToolPolicyDecision.ask,
      },
    );

    await fixture.strategy.start();
    await fixture.resolveApproval(true);

    expect(fixture.run.state, RunState.waiting);
    expect(fixture.executable.completed, <int>[1, 2]);
    expect(fixture.model.requests, hasLength(1));
    expect(fixture.events.whereType<RunInterrupted>(), hasLength(2));
    await fixture.resolveApproval(false);

    expect(fixture.run.state, RunState.completed);
    expect(fixture.model.requests, hasLength(2));
    expect(
      fixture.outcomes.last.outcome.disposition,
      ToolOutcomeDisposition.userRejected,
    );
  });

  test(
    'approval revalidates bindings without dropping remaining proposals',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(
            decisions: <int, ToolPolicyDecision>{2: ToolPolicyDecision.ask},
          );
      await fixture.strategy.start();
      fixture.executable.stale = true;

      await fixture.resolveApproval(true);

      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.completed, <int>[1]);
      expect(fixture.model.requests, hasLength(2));
      expect(fixture.outcomes.last.providerCallId, 'call-2');
      expect(
        fixture.outcomes.last.outcome.failureKind,
        ToolFailureKind.staleBinding,
      );
      final ToolProposalFailure failure = fixture.model.requests.last.input
          .whereType<SemanticToolProposalFailureInput>()
          .single
          .failure;
      expect(failure.providerCallId, 'call-3');
      expect(failure.kind, ToolProposalFailureKind.staleBinding);
    },
  );

  test(
    'final permitted model invocation cannot start a proposed batch',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(maxModelInvocations: 1);

      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );

      expect(fixture.run.state, RunState.failed);
      expect(
        fixture.run.failure,
        isA<ModelInvocationLimitReached>().having(
          (error) => error.maximum,
          'maximum',
          1,
        ),
      );
      expect(fixture.model.requests, hasLength(1));
      expect(
        fixture.events.whereType<ModelOutputObserved>().where(
          (ModelOutputObserved event) => event.item is ModelToolProposalOutput,
        ),
        hasLength(3),
      );
      expect(fixture.events.whereType<ToolInvocationPrepared>(), isEmpty);
      expect(fixture.events.whereType<ToolPolicyEvaluated>(), isEmpty);
      expect(fixture.executable.timeline, isEmpty);
      expect(fixture.run.interruptions, isEmpty);
      expect(fixture.session.snapshot().entries.single.role, 'user');
    },
  );

  for (final ModelSettlement settlement in <ModelSettlement>[
    ModelSettlement.incomplete,
    ModelSettlement.refused,
  ]) {
    test(
      '$settlement never executes an observed multi-proposal batch',
      () async {
        final HostedChatBatchFixture fixture =
            await HostedChatBatchFixture.create(
              settlement: settlement,
              maxModelInvocations: 1,
            );

        await fixture.strategy.start();

        expect(
          fixture.run.state,
          settlement == ModelSettlement.refused
              ? RunState.completed
              : RunState.failed,
        );
        expect(fixture.model.requests, hasLength(1));
        expect(fixture.events.whereType<ToolInvocationPrepared>(), isEmpty);
        expect(fixture.executable.timeline, isEmpty);
        if (settlement == ModelSettlement.incomplete) {
          expect(fixture.run.failure, isA<ModelInvocationIncomplete>());
        }
      },
    );
  }

  test(
    'model failure after multiple proposals remains a model failure',
    () async {
      final StateError failure = StateError('Provider failed.');
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(modelFailure: failure);

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.failed);
      expect(fixture.run.failure, same(failure));
      expect(
        fixture.events.whereType<ModelInvocationFailed>().single.error,
        same(failure),
      );
      expect(fixture.events.whereType<ToolInvocationPrepared>(), isEmpty);
      expect(fixture.executable.timeline, isEmpty);
    },
  );

  for (final BatchInfrastructureFailure failure
      in BatchInfrastructureFailure.values) {
    // Keep the reporter name independent of the shared fixture's enum name.
    test(
      '_InfrastructureFailure.${failure.name} returns a tool failure and finishes the batch',
      () async {
        final HostedChatBatchFixture fixture =
            await HostedChatBatchFixture.create(infrastructureFailure: failure);

        await fixture.strategy.start();

        expect(fixture.run.state, RunState.completed);
        expect(fixture.model.requests, hasLength(2));
        expect(fixture.model.completedAtInvocation.last, <int>[1, 3]);
        expect(
          fixture.outcomes.map(
            (SemanticToolOutcomeInput item) => item.providerCallId,
          ),
          <String>['call-1', 'call-2', 'call-3'],
        );
        expect(
          fixture.outcomes.map(
            (SemanticToolOutcomeInput item) => item.outcome.disposition,
          ),
          <ToolOutcomeDisposition>[
            ToolOutcomeDisposition.success,
            ToolOutcomeDisposition.failure,
            ToolOutcomeDisposition.success,
          ],
        );
        final ToolOutcome outcome = fixture.outcomes[1].outcome;
        final ToolInvocationActivity activity =
            fixture.strategy.activity.snapshot.tools[1];
        expect(activity.outcome!.disposition, ToolOutcomeDisposition.failure);
        expect(activity.outcome!.failureKind, ToolFailureKind.infrastructure);
        expect(
          activity.effects == null,
          failure == BatchInfrastructureFailure.effectDescription,
        );
        if (failure == BatchInfrastructureFailure.policyEvaluation) {
          expect(
            activity.effects!.effects,
            contains(ToolEffect.sourceMutation),
          );
          expect(activity.changes.map((c) => c.kind), [
            ToolActivityKind.prepared,
            ToolActivityKind.policyFailed,
            ToolActivityKind.completed,
          ]);
          expect(activity.changes[1].effects, same(activity.effects));
        }
        expect(outcome.failureKind, ToolFailureKind.infrastructure);
        final bool executionStarted =
            failure == BatchInfrastructureFailure.execution ||
            failure == BatchInfrastructureFailure.missingTerminal;
        expect(
          outcome.effectCertainty,
          executionStarted
              ? EffectCertainty.uncertain
              : EffectCertainty.knownNotOccurred,
        );
        expect(fixture.executable.timeline, <String>[
          'start-1',
          'complete-1',
          if (executionStarted) 'start-2',
          'start-3',
          'complete-3',
        ]);
        final List<ExecutionEvent> events = fixture.events.toList();
        final int failureIndex = events.indexWhere(
          (ExecutionEvent event) => switch (event) {
            ToolInvocationCompleted(:final invocationId) ||
            ToolExecutionCompleted(
              :final invocationId,
            ) => invocationId.value == 'batch-run-tool-2',
            _ => false,
          },
        );
        expect(failureIndex, greaterThanOrEqualTo(0));
        expect(
          events[failureIndex].runtimeType,
          executionStarted ? ToolExecutionCompleted : ToolInvocationCompleted,
        );
        expect(
          events[failureIndex + 1],
          isA<ToolInvocationPrepared>().having(
            (ToolInvocationPrepared event) =>
                event.invocation.proposal.providerCallId,
            'next proposal',
            'call-3',
          ),
        );
        expect(events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(events.whereType<RunFailed>(), isEmpty);
      },
    );
  }

  test(
    'zero proposals completes with assistant output in the only slot',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(
            proposalCount: 0,
            maxModelInvocations: 1,
          );

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.completed);
      expect(fixture.model.requests, hasLength(1));
      expect(fixture.executable.timeline, isEmpty);
      expect(fixture.session.snapshot().entries.last.content, 'Complete.');
    },
  );
}
