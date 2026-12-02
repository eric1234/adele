import 'dart:async';

import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/hosted_chat_fixture.dart';
import '../../../../../app/test/support/orchestration_test_lifecycle.dart';

void main() {
  test(
    'allow executes without interruption and preserves proposal context',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
      );

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.executions, 1);
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
      expect(
        fixture.run.journal.records
            .map((ExecutionEventRecord record) => record.event)
            .whereType<RunInterrupted>(),
        isEmpty,
      );
    },
  );

  test('incomplete settlement fails without executing proposed tool', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.allow,
      settlement: ModelSettlement.incomplete,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.failed);
    expect(fixture.run.failure, isA<ModelInvocationIncomplete>());
    expect(fixture.executable.executions, 0);
    final RunActivitySnapshot activity = fixture.strategy.activity.snapshot;
    expect(activity.state, RunState.failed);
    expect(activity.failure, isNotNull);
    expect(activity.models.single.settlement, ModelSettlement.incomplete);
    expect(
      activity.models.single.incompleteReason,
      ModelIncompleteReason.outputLimit,
    );
    expect(activity.models.single.metadata!.effectiveModel, 'fixture-v1');
    expect(activity.models.single.outputs, hasLength(1));
    expect(activity.tools, isEmpty);
    expect(
      fixture.run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ModelInvocationSettled>()
          .single
          .settlement,
      ModelSettlement.incomplete,
    );
  });

  test('refused settlement records refusal and never executes tool', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.allow,
      settlement: ModelSettlement.refused,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.completed);
    expect(fixture.executable.executions, 0);
    expect(
      fixture.run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ModelInvocationSettled>()
          .single
          .settlement,
      ModelSettlement.refused,
    );
  });

  test('continuation preserves proposal-before-text output order', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.allow,
      proposalBeforeText: true,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.completed);
    expect(fixture.model.sawPreservedOutputOrder, isTrue);
  });

  test('deny continues without interruption or execution', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.deny,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.completed);
    expect(fixture.executable.executions, 0);
    expect(
      fixture.strategy.lastToolOutcome?.disposition,
      ToolOutcomeDisposition.policyDenied,
    );
    final ToolInvocationActivity denied =
        fixture.strategy.activity.snapshot.tools.single;
    expect(denied.outcome!.disposition, ToolOutcomeDisposition.policyDenied);
    expect(denied.changes.map((c) => c.kind), [
      ToolActivityKind.prepared,
      ToolActivityKind.policyEvaluated,
      ToolActivityKind.completed,
    ]);
    expect(denied.changes[1].policyDecision, ToolActivityPolicyDecision.deny);
    expect(
      fixture.run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ToolExecutionStarted>(),
      isEmpty,
    );
    expect(
      fixture.run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ToolInvocationCompleted>(),
      hasLength(1),
    );
  });

  test(
    'unknown proposal continues without creating a ToolInvocation',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
        modelAlias: 'unknown_tool',
      );

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.completed);
      expect(fixture.model.invocations, 2);
      expect(fixture.strategy.lastToolInvocation, isNull);
      expect(fixture.executable.executions, 0);
      expect(
        fixture.run.journal.records
            .map((ExecutionEventRecord record) => record.event)
            .whereType<ToolInvocationPrepared>(),
        isEmpty,
      );
    },
  );

  test(
    'contributor retirement during inference becomes proposal failure',
    () async {
      final ExtensionRegistry extensions = ExtensionRegistry();
      final InspectionExecutable executable = InspectionExecutable();
      final ExtensionRegistration generationA = extensions.register(
        point: modelToolContributions,
        id: ExtensionId('dev.adele.test.in-flight-tools'),
        value: _RetiringContribution(executable),
      );
      final SessionId sessionId = SessionId('session-in-flight-retirement');
      final ChatStrategyPlugin chat = ChatStrategyPlugin(
        maxModelInvocations: 8,
      );
      addTearDown(chat.activate(extensions).close);
      final OrchestrationTestLifecycle topology =
          await OrchestrationTestLifecycle.create(extensions, sessionId);
      final Session session = topology.createSession(chatStrategyId);
      chat.sessions.obtain(session.id).appendUserMessage('Inspect.');
      final _RetiringProposalModel model = _RetiringProposalModel(
        generationA.close,
      );
      final ToolCatalog catalog = await ModelToolComposer(
        extensions,
      ).materialize(_NoHostServices(sessionId));
      final SessionOrchestrationRun strategy =
          await createSessionOrchestrationRun(
            lifecycle: topology.lifecycle,
            contextComposer: InferenceContextComposer(extensions),
            sessionId: session.id,
            runId: RunId('run-in-flight-retirement'),
            model: model,
            toolCatalog: catalog,
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );
      final AgentRun run = strategy.run;

      await strategy.start();

      expect(run.state, RunState.completed);
      expect(model.invocations, 2);
      expect(model.sawCorrelatedStaleFailure, isTrue);
      expect(strategy.lastToolInvocation, isNull);
      expect(executable.executions, 0);
      final Iterable<ExecutionEvent> events = run.journal.records.map(
        (ExecutionEventRecord record) => record.event,
      );
      expect(events.whereType<ToolInvocationPrepared>(), isEmpty);
      expect(events.whereType<ToolExecutionStarted>(), isEmpty);
    },
  );

  test('model invocation limit fails an accidental tool loop', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.allow,
      alwaysPropose: true,
      maxModelInvocations: 2,
    );

    await fixture.strategy.start();

    expect(fixture.run.state, RunState.failed);
    expect(
      fixture.run.failure,
      isA<ModelInvocationLimitExceeded>().having(
        (ModelInvocationLimitExceeded error) => error.maximum,
        'maximum',
        2,
      ),
    );
    expect(fixture.model.invocations, 2);
    expect(fixture.executable.executions, 1);
  });

  test(
    'Chat approval continuation reuses instructions from Run preparation',
    () async {
      var selection = 'first';
      var revision = 'initial';
      final captures = <(Session, RunId)>[];
      final fixture = await createHostedChatFixture(
        ToolPolicyDecision.ask,
        source: InferenceContextSourceContribution.runBound(
          failureMode: InferenceContextFailureMode.required,
          captureRun: (session, runId) async {
            captures.add((session, runId));
            return [
              InferenceInstructionMaterial(
                key: 'note',
                text: '$selection:$revision',
              ),
            ];
          },
        ),
      );
      expect(captures.single.$1, same(fixture.session));
      expect(captures.single.$2, fixture.run.id);
      selection = 'second';
      await fixture.strategy.start();
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.lifecycle.hasSessionExecution(fixture.session), isTrue);
      final first = fixture.model.requests.single;
      expect(first.instructions, endsWith('first:initial'));

      revision = 'updated';
      await fixture.strategy.resolveApproval(approvePendingTool(fixture.run));
      expect(fixture.run.state, RunState.completed);
      expect(fixture.lifecycle.hasSessionExecution(fixture.session), isFalse);
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
      expect(fixture.executable.executions, 1);
      expect(captures, hasLength(1));
      expect(
        fixture.model.requests.last.instructions,
        endsWith('first:initial'),
      );
    },
  );

  test('Chat inference material carries host instructions', () async {
    final HostedChatFixture fixture = await createHostedChatFixture(
      ToolPolicyDecision.allow,
      instructions: 'Use source tools before answering.',
    );
    await fixture.strategy.start();
    final SemanticModelRequest request = fixture.model.requests.first;
    expect(
      request.instructions,
      '$chatToolNarrationGuidance\n\nUse source tools before answering.',
    );
    expect(fixture.model.requests.last.instructions, request.instructions);
    expect(request.input.single, isA<SemanticMessageInput>());
    expect(request.context.sourceResults, isEmpty);
    expect(
      request.context.instructionGroups.single,
      isA<StrategyInstructionGroup>(),
    );
    expect(request.input, same(request.context.input));
    expect(
      (request.input.single as SemanticMessageInput).role,
      SemanticMessageRole.user,
    );
    expect((request.input.single as SemanticMessageInput).content, 'Inspect.');
    expect(fixture.model.requests, hasLength(2));
    expect(fixture.model.sawCorrelatedContinuation, isTrue);
    expect(
      fixture.model.requests.map(
        (SemanticModelRequest request) => request.invocationId.value,
      ),
      <String>['run-1-model-1', 'run-1-model-2'],
    );
    for (final SemanticModelRequest request in fixture.model.requests) {
      expect(request.tools.tools, hasLength(1));
      expect(
        request.tools.byAlias('inspect_resource')!.executable,
        same(fixture.executable),
      );
    }
    expect(fixture.run.state, RunState.completed);
  });

  test(
    'Chat receives structured source groups without partial optional context',
    () async {
      const String instructions = ' \tKeep strategy instructions.\r\n';
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
        instructions: instructions,
      );
      final ExtensionId firstId = ExtensionId('dev.adele.test.context.a');
      final ExtensionId failedId = ExtensionId('dev.adele.test.context.b');
      final ExtensionId emptyId = ExtensionId('dev.adele.test.context.c');
      final ExtensionId lastId = ExtensionId('dev.adele.test.context.d');
      final StateError failure = StateError('Optional source failed.');
      final InferenceInstructionMaterial first = InferenceInstructionMaterial(
        key: 'shared',
        text: 'First source.',
        revision: 'revision-a',
      );
      final InferenceInstructionMaterial last = InferenceInstructionMaterial(
        key: 'shared',
        text: 'Last source.',
      );
      final List<InferenceContextSourceContext> contexts =
          <InferenceContextSourceContext>[];
      final List<ExtensionId> captures = <ExtensionId>[];
      Iterable<InferenceContextMaterial> partial() sync* {
        yield InferenceInstructionMaterial(
          key: 'partial',
          text: 'Must never reach the model.',
        );
        throw failure;
      }

      // Registration order is deliberately not source identity order.
      fixture.registerSource(
        lastId,
        snapshot: (InferenceContextSourceContext context) async {
          captures.add(lastId);
          return <InferenceContextMaterial>[last];
        },
      );
      fixture.registerSource(
        failedId,
        failureMode: InferenceContextFailureMode.optional,
        snapshot: (InferenceContextSourceContext context) async {
          captures.add(failedId);
          return partial();
        },
      );
      fixture.registerSource(
        emptyId,
        snapshot: (InferenceContextSourceContext context) async {
          captures.add(emptyId);
          return const <InferenceContextMaterial>[];
        },
      );
      fixture.registerSource(
        firstId,
        snapshot: (InferenceContextSourceContext context) async {
          contexts.add(context);
          captures.add(firstId);
          expect(context.session, same(fixture.session));
          expect(context.runId, fixture.run.id);
          return <InferenceContextMaterial>[first];
        },
      );

      await fixture.strategy.start();

      expect(fixture.run.state, RunState.completed);
      expect(fixture.model.requests, hasLength(2));
      expect(captures, <ExtensionId>[
        firstId,
        failedId,
        emptyId,
        lastId,
        firstId,
        failedId,
        emptyId,
        lastId,
      ]);
      expect(contexts, hasLength(2));
      expect(contexts.last, isNot(same(contexts.first)));
      for (final SemanticModelRequest request in fixture.model.requests) {
        final InferenceContextSnapshot snapshot = request.context;
        expect(
          snapshot.instructionGroups.first,
          isA<StrategyInstructionGroup>(),
        );
        expect(
          (snapshot.instructionGroups.first as StrategyInstructionGroup)
              .instructions,
          '$chatToolNarrationGuidance\n\n$instructions',
        );
        final List<SourceInstructionGroup> groups = snapshot.instructionGroups
            .whereType<SourceInstructionGroup>()
            .toList();
        expect(
          groups.map((SourceInstructionGroup group) => group.sourceId),
          <ExtensionId>[firstId, lastId],
        );
        final InferenceInstructionMaterial capturedFirst =
            groups.first.materials.single;
        final InferenceInstructionMaterial capturedLast =
            groups.last.materials.single;
        expect(capturedFirst.key, 'shared');
        expect(capturedFirst.text, 'First source.');
        expect(capturedFirst.revision, 'revision-a');
        expect(capturedLast.key, 'shared');
        expect(capturedLast.text, 'Last source.');
        expect(capturedLast.revision, isNull);
        expect(snapshot.sourceResults, hasLength(4));
        expect(
          snapshot.sourceResults.map(
            (InferenceContextSourceResult result) => result.sourceId,
          ),
          <ExtensionId>[firstId, failedId, emptyId, lastId],
        );
        expect(
          snapshot.sourceResults.map(
            (InferenceContextSourceResult result) => result.status,
          ),
          <InferenceContextSourceStatus>[
            InferenceContextSourceStatus.contributed,
            InferenceContextSourceStatus.omitted,
            InferenceContextSourceStatus.empty,
            InferenceContextSourceStatus.contributed,
          ],
        );
        final InferenceContextSourceResult omitted = snapshot.sourceResults[1];
        expect(omitted.failureMode, InferenceContextFailureMode.optional);
        expect(omitted.materials, isEmpty);
        expect(omitted.failure!.sourceId, failedId);
        expect(omitted.failure!.cause, same(failure));
        final InferenceContextSourceResult empty = snapshot.sourceResults[2];
        expect(empty.failureMode, InferenceContextFailureMode.required);
        expect(empty.materials, isEmpty);
        expect(empty.failure, isNull);
        expect(snapshot.sourceResults.first.failure, isNull);
        expect(snapshot.sourceResults.last.failure, isNull);
        expect(request.instructions, renderInferenceInstructions(snapshot));
        expect(
          request.instructions,
          '$chatToolNarrationGuidance\n\n$instructions\n\nFirst source.\n\nLast source.',
        );
        expect(request.instructions, contains('First source.'));
        expect(request.instructions, contains('Last source.'));
        expect(
          request.instructions,
          isNot(contains('Must never reach the model.')),
        );
        expect(request.input, same(snapshot.input));
        expect(request.tools.tools, hasLength(1));
        expect(
          request.tools.byAlias('inspect_resource')!.executable,
          same(fixture.executable),
        );
        expect(
          () => snapshot.instructionGroups.clear(),
          throwsUnsupportedError,
        );
        expect(() => snapshot.sourceResults.clear(), throwsUnsupportedError);
        expect(() => snapshot.input.clear(), throwsUnsupportedError);
        expect(() => groups.first.materials.clear(), throwsUnsupportedError);
      }
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
      expect(fixture.executable.executions, 1);
      expect(
        fixture.history.snapshot().entries.map(
          (ChatEntry entry) => entry.content,
        ),
        <String>['Inspect.', 'Complete.'],
      );
      expect(fixture.history.instructions, instructions);
      expect(
        journalEvents(fixture.run).whereType<ModelInvocationFailed>(),
        isEmpty,
      );
      expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
    },
  );

  test(
    'approved Run retains exact Chat generation; fresh Run resolves replacement',
    () async {
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatSessionStore sessions = ChatSessionStore();
      final ChatStrategyPlugin chatA = ChatStrategyPlugin(
        sessions: sessions,
        maxModelInvocations: 8,
      );
      final ExtensionRegistration generationA = chatA.activate(extensions);
      addTearDown(generationA.close);
      final OrchestrationTestLifecycle topology =
          await OrchestrationTestLifecycle.create(
            extensions,
            SessionId('generation-session'),
          );
      final Session session = topology.createSession(chatStrategyId);
      final ChatSessionState history = sessions.obtain(session.id)
        ..instructions = 'Generation A'
        ..appendUserMessage('Inspect.');
      final ResolvedOrchestrationStrategy bindingA = topology.lifecycle
          .resolveSessionStrategy(session.id);
      final HostedChatModel modelA = HostedChatModel();
      final InspectionExecutable executable = InspectionExecutable();
      final ToolCatalog catalog = inspectionToolCatalog(executable);
      final SessionOrchestrationRun runA = await createSessionOrchestrationRun(
        lifecycle: topology.lifecycle,
        contextComposer: InferenceContextComposer(extensions),
        sessionId: session.id,
        runId: RunId('generation-run-a'),
        model: modelA,
        toolCatalog: catalog,
        policy: const FixedToolPolicy(ToolPolicyDecision.ask),
      );
      await runA.start();
      expect(runA.run.state, RunState.waiting);
      expect(modelA.invocations, 1);
      expect(
        modelA.requests.single.instructions,
        '$chatToolNarrationGuidance\n\nGeneration A',
      );
      expect(executable.executions, 0);
      final ToolApprovalResolution approval = approvePendingTool(runA.run);
      final ToolInvocation retainedInvocation = runA.lastToolInvocation!;
      final List<ExecutionEventRecord> beforeResume = runA.run.journal.records;
      expect(
        retainedInvocation.tool,
        same(modelA.requests.single.tools.byAlias('inspect_resource')),
      );
      expect(journalEvents(runA.run).whereType<RunInterrupted>(), hasLength(1));
      expect(
        journalEvents(
          runA.run,
        ).whereType<ToolPolicyEvaluated>().single.decision,
        ToolPolicyDecision.ask,
      );

      await generationA.close();
      final ChatStrategyPlugin chatB = ChatStrategyPlugin(
        sessions: sessions,
        maxModelInvocations: 8,
      );
      // Observe the real plugin materializer, without substituting its execution.
      final ExtensionRegistry activationRegistryB = ExtensionRegistry();
      addTearDown(chatB.activate(activationRegistryB).close);
      final ResolvedOrchestrationStrategy activatedB =
          OrchestrationStrategyResolver(
            activationRegistryB,
          ).resolve(chatStrategyId);
      final List<Session> materializedB = <Session>[];
      final List<String> callbacksB = <String>[];
      addTearDown(
        extensions
            .register(
              point: orchestrationStrategyContributions,
              id: activatedB.binding.id,
              value: OrchestrationStrategyContribution(
                strategyId: chatStrategyId,
                materialize: (OrchestrationStrategyHostContext context) async {
                  materializedB.add(context.session);
                  return _ObservedExecution(
                    await activatedB.materialize(context),
                    callbacksB,
                  );
                },
              ),
            )
            .close,
      );
      final ResolvedOrchestrationStrategy bindingB = topology.lifecycle
          .resolveSessionStrategy(session.id);
      expect(bindingB.binding.id, bindingA.binding.id);
      expect(bindingB.binding, isNot(same(bindingA.binding)));
      expect(bindingA.validateBinding, throwsA(isA<StaleExtensionBinding>()));
      bindingB.validateBinding();
      expect(chatB.sessions.obtain(session.id), same(history));

      await expectLater(
        runA.resolveApproval(approval),
        throwsA(isA<StaleExtensionBinding>()),
      );

      expect(runA.run.state, RunState.failed);
      expect(runA.run.failure, isA<StaleExtensionBinding>());
      expect(runA.run.interruptions, isEmpty);
      expect(runA.lastToolInvocation, same(retainedInvocation));
      expect(runA.lastToolOutcome, isNull);
      expect(modelA.invocations, 1);
      expect(executable.executions, 0);
      expect(materializedB, isEmpty);
      expect(callbacksB, isEmpty);
      expect(
        history.snapshot().entries.map((ChatEntry entry) => entry.content),
        <String>['Inspect.'],
      );
      expect(
        runA.run.journal.records.take(beforeResume.length),
        orderedEquals(beforeResume),
      );
      expect(runA.run.journal.records, hasLength(beforeResume.length + 1));
      expect(
        journalEvents(runA.run).whereType<RunFailed>().single.error,
        same(runA.run.failure),
      );
      expect(
        journalEvents(runA.run).whereType<RunInterruptionResolved>(),
        isEmpty,
      );
      expect(
        journalEvents(runA.run).whereType<ToolExecutionStarted>(),
        isEmpty,
      );

      final HostedChatModel modelB = HostedChatModel();
      chatB.sessions.obtain(session.id).instructions = 'Generation B';
      final SessionOrchestrationRun runB = await createSessionOrchestrationRun(
        lifecycle: topology.lifecycle,
        contextComposer: InferenceContextComposer(extensions),
        sessionId: session.id,
        runId: RunId('generation-run-b'),
        model: modelB,
        toolCatalog: catalog,
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
      );
      expect(materializedB.single, same(session));
      expect(callbacksB, isEmpty);
      await runB.start();

      expect(callbacksB, <String>['start']);
      expect(runB.run.state, RunState.completed);
      expect(runB.run.sessionId, runA.run.sessionId);
      expect(runB.run.id, isNot(runA.run.id));
      expect(runB.lastToolInvocation!.context.runId, runB.run.id);
      expect(runB.lastToolInvocation!.context.sessionId, session.id);
      expect(modelB.invocations, 2);
      expect(
        modelB.requests.first.instructions,
        '$chatToolNarrationGuidance\n\nGeneration B',
      );
      expect(modelB.sawCorrelatedContinuation, isTrue);
      expect(executable.executions, 1);
      expect(history.snapshot().entries.last.role, 'assistant');
      expect(history.snapshot().entries.last.content, 'Complete.');
      expect(topology.lifecycle.store.session(session.id), same(session));
      expect(session.strategyId, chatStrategyId);
      expect(runA.run.state, RunState.failed);
      expect(modelA.invocations, 1);
      expect(runA.run.journal.records, hasLength(beforeResume.length + 1));
    },
  );

  for (final bool duringModel in <bool>[true, false]) {
    test(
      'Chat retirement during in-flight ${duringModel ? 'model' : 'tool'} work fails at the next host boundary',
      () async {
        final ExtensionRegistry extensions = ExtensionRegistry();
        final ChatStrategyPlugin chat = ChatStrategyPlugin(
          maxModelInvocations: 8,
        );
        final ExtensionRegistration generation = chat.activate(extensions);
        addTearDown(generation.close);
        final OrchestrationTestLifecycle topology =
            await OrchestrationTestLifecycle.create(
              extensions,
              SessionId('retiring-chat-session'),
            );
        final Session session = topology.createSession(chatStrategyId);
        final ChatSessionState history = chat.sessions.obtain(session.id)
          ..appendUserMessage('Inspect.');
        final InspectionExecutable executable = InspectionExecutable();
        final HostedChatModel model = HostedChatModel();
        final Completer<void> started = Completer<void>();
        final Completer<void> release = Completer<void>();
        Future<void> suspend() async {
          started.complete();
          await release.future;
        }

        if (duringModel) {
          model.beforeSettlement = suspend;
        } else {
          executable.beforeTerminal = suspend;
        }
        final SessionOrchestrationRun execution =
            await createSessionOrchestrationRun(
              lifecycle: topology.lifecycle,
              contextComposer: InferenceContextComposer(extensions),
              sessionId: session.id,
              runId: RunId('retiring-chat-run'),
              model: model,
              toolCatalog: inspectionToolCatalog(executable),
              policy: const FixedToolPolicy(ToolPolicyDecision.allow),
            );
        final Future<void> running = execution.start();
        await started.future;
        expect(execution.run.state, RunState.running);
        expect(model.invocations, 1);
        expect(executable.executions, duringModel ? 0 : 1);
        expect(
          journalEvents(execution.run).whereType<ModelInvocationStarted>(),
          hasLength(1),
        );
        expect(
          journalEvents(execution.run).whereType<ModelOutputObserved>(),
          hasLength(1),
        );
        expect(
          journalEvents(execution.run).whereType<ToolExecutionCompleted>(),
          isEmpty,
        );
        await generation.close();
        expect(execution.run.state, RunState.running);
        expect(execution.run.failure, isNull);
        final Future<void> failed = expectLater(
          running,
          throwsA(isA<StaleExtensionBinding>()),
        );
        release.complete();
        await failed;

        expect(execution.run.state, RunState.failed);
        expect(execution.run.failure, isA<StaleExtensionBinding>());
        expect(model.invocations, 1);
        expect(
          journalEvents(execution.run).whereType<ModelOutputObserved>(),
          hasLength(1),
        );
        expect(
          journalEvents(
            execution.run,
          ).whereType<ModelInvocationSettled>().single.settlement,
          ModelSettlement.completed,
        );
        expect(
          journalEvents(execution.run).whereType<ModelInvocationFailed>(),
          isEmpty,
        );
        expect(
          journalEvents(execution.run).whereType<ToolInvocationPrepared>(),
          hasLength(duringModel ? 0 : 1),
        );
        expect(
          journalEvents(execution.run).whereType<ToolExecutionStarted>(),
          hasLength(duringModel ? 0 : 1),
        );
        expect(
          journalEvents(execution.run).whereType<ToolExecutionCompleted>(),
          hasLength(duringModel ? 0 : 1),
        );
        expect(
          journalEvents(execution.run).whereType<RunFailed>().single.error,
          same(execution.run.failure),
        );
        final List<ExecutionEvent> events = journalEvents(
          execution.run,
        ).toList();
        expect(
          events[events.length - 2],
          duringModel
              ? isA<ModelInvocationSettled>()
              : isA<ToolExecutionCompleted>(),
        );
        expect(events.last, isA<RunFailed>());
        final RunActivitySnapshot activity = execution.activity.snapshot;
        expect(activity.state, RunState.failed);
        expect(activity.failure, isNotNull);
        expect(activity.models.single.settlement, ModelSettlement.completed);
        expect(
          activity.models.single.terminalSequence,
          lessThan(activity.sequence),
        );
        expect(activity.models.single.outputs, hasLength(1));
        if (!duringModel) {
          expect(
            activity.tools.single.outcome!.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(
            activity.tools.single.changes.last.sequence,
            lessThan(activity.sequence),
          );
        }
        expect(events.whereType<RunCancelled>(), isEmpty);
        expect(events.whereType<RunCompleted>(), isEmpty);
        if (duringModel) {
          expect(execution.lastToolInvocation, isNull);
          expect(execution.lastToolOutcome, isNull);
        } else {
          expect(
            execution.lastToolInvocation,
            same(events.whereType<ToolInvocationPrepared>().single.invocation),
          );
          expect(
            execution.lastToolOutcome,
            same(events.whereType<ToolExecutionCompleted>().single.outcome),
          );
          expect(
            execution.lastToolOutcome!.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(
            execution.lastToolOutcome!.effectCertainty,
            EffectCertainty.knownOccurred,
          );
        }
        expect(executable.executions, duringModel ? 0 : 1);
        expect(
          history.snapshot().entries.map((ChatEntry entry) => entry.content),
          <String>['Inspect.'],
        );
      },
    );
  }
}

final class _NoHostServices implements ModelToolHostContext {
  const _NoHostServices(this.sessionId);

  @override
  final SessionId sessionId;

  @override
  Future<T> requireHostService<T extends Object>() =>
      throw StateError('No host service is required by this test.');
}

final class _RetiringContribution implements ModelToolContribution {
  const _RetiringContribution(this.executable);

  final ToolExecutable executable;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async => <ToolRegistration>[
    ToolRegistration(
      definition: ToolDefinition(
        id: ToolId('dev.adele.test.in-flight-tool'),
        description: 'Inspect during a lifecycle race.',
      ),
      modelDefinition: ModelToolDefinition(
        alias: 'inspect_in_flight',
        description: 'Inspect during a lifecycle race.',
        argumentsSchema: const <String, Object?>{},
      ),
      executable: executable,
    ),
  ];
}

final class _RetiringProposalModel implements ModelPort {
  _RetiringProposalModel(this.retire);

  final Future<void> Function() retire;
  int invocations = 0;
  bool sawCorrelatedStaleFailure = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    invocations++;
    final List<SemanticToolProposalFailureInput> failures = request.input
        .whereType<SemanticToolProposalFailureInput>()
        .toList(growable: false);
    if (failures.isEmpty) {
      expect(request.tools.byAlias('inspect_in_flight'), isNotNull);
      await retire();
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelToolProposalOutput(
          ProviderToolProposal(
            providerCallId: 'provider-in-flight',
            alias: 'inspect_in_flight',
            arguments: const <String, Object?>{
              'uri': 'file:///tmp/example.dart',
            },
          ),
        ),
      );
    } else {
      final ToolProposalFailure failure = failures.single.failure;
      sawCorrelatedStaleFailure =
          failure.kind == ToolProposalFailureKind.staleBinding &&
          failure.providerCallId == 'provider-in-flight' &&
          request.input.whereType<SemanticToolProposalInput>().any(
            (SemanticToolProposalInput item) =>
                item.proposal.providerCallId == failure.providerCallId,
          );
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput('Continued after stale proposal.'),
      );
    }
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: ModelSettlement.completed,
      metadata: ModelTerminalMetadata(effectiveModel: 'retirement-fixture-v1'),
    );
  }
}

final class _ObservedExecution implements OrchestrationExecution {
  _ObservedExecution(this.delegate, this.callbacks);

  final OrchestrationExecution delegate;
  final List<String> callbacks;

  @override
  Future<void> close() => delegate.close();

  @override
  Future<void> start() {
    callbacks.add('start');
    return delegate.start();
  }

  @override
  Future<void> resolveApproval(ToolApprovalResolution resolution) {
    callbacks.add('resolveApproval');
    return delegate.resolveApproval(resolution);
  }
}
