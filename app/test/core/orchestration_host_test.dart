import 'dart:async';
import 'dart:convert';

import 'package:adele_desktop/core/inference_context_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/run_activity_projection.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import '../support/fixed_tool_policy.dart';
import '../support/hosted_chat_batch_fixture.dart';
import '../support/hosted_chat_fixture.dart';
import '../support/orchestration_test_lifecycle.dart';

void main() {
  group('native strategy model invocation limit', () {
    final strategyId = OrchestrationStrategyId('dev.adele.test.bounded');
    final material = StrategyInferenceMaterial(input: []);
    final denied = throwsA(isA<InvalidRunOperation>());
    late ExtensionRegistry extensions;
    late OrchestrationTestLifecycle topology;
    late Session session;
    late _ScriptedExecution execution;
    late HostedChatModel model;
    late InspectionExecutable tool;

    setUp(() async {
      extensions = ExtensionRegistry();
      addTearDown(
        extensions
            .register(
              point: orchestrationStrategyContributions,
              id: ExtensionId(strategyId.value),
              value: OrchestrationStrategyContribution(
                strategyId: strategyId,
                materialize: (context) =>
                    execution = _ScriptedExecution(context.host),
              ),
            )
            .close,
      );
      topology = await OrchestrationTestLifecycle.create(
        extensions,
        SessionId('bounded-session'),
      );
      addTearDown(topology.lifecycle.close);
      session = topology.createSession(strategyId);
      model = HostedChatModel();
      tool = InspectionExecutable();
    });

    Future<SessionOrchestrationRun> create(
      String id,
      int maximum, {
      OrchestrationTestLifecycle? otherTopology,
      Session? otherSession,
    }) async {
      final run = await createSessionOrchestrationRun(
        runId: RunId(id),
        maxModelInvocations: maximum,
        lifecycle: (otherTopology ?? topology).lifecycle,
        sessionId: (otherSession ?? session).id,
        contextComposer: InferenceContextComposer(extensions),
        model: model,
        toolCatalog: inspectionToolCatalog(tool),
        policy: const FixedToolPolicy(ToolPolicyDecision.ask),
      );
      addTearDown(run.close);
      return run;
    }

    test(
      'nonpositive limits reject construction before materialization',
      () async {
        for (final limit in [0, -1]) {
          await expectLater(create('invalid', limit), throwsRangeError);
          expect(topology.lifecycle.hasSessionExecution(session), isFalse);
        }
        expect(model.requests, isEmpty);
      },
    );

    for (final proactive in [false, true]) {
      test(
        '${proactive ? 'check' : 'direct invoke'} terminally refuses N+1',
        () async {
          final run = await create('bounded', 2);
          var preparations = 0;
          addTearDown(
            extensions
                .register(
                  point: inferenceContextSources,
                  id: ExtensionId('dev.adele.test.bounded.source'),
                  value: InferenceContextSourceContribution(
                    failureMode: InferenceContextFailureMode.required,
                    snapshot: (_) async {
                      preparations++;
                      return [];
                    },
                  ),
                )
                .close,
          );

          final host = execution.host;
          late InvalidRunOperation refusal;
          execution.onStart = () async {
            host.start();
            for (var i = 0; i < 2; i++) {
              if (proactive) {
                await host.requireModelInvocationAvailable();
                await host.requireModelInvocationAvailable();
              }
              await host.invokeModel(material);
            }
            try {
              if (proactive) {
                await host.requireModelInvocationAvailable();
              } else {
                await host.invokeModel(material);
              }
              fail('Over-budget operations must refuse before returning.');
            } on InvalidRunOperation catch (error) {
              refusal = error;
            }
            expect(host.state, RunState.failed);
            expect(host.complete, denied);
            host.fail(StateError('Secondary strategy error.'));
            await expectLater(host.invokeModel(material), denied);
          };
          await run.start();
          expect(preparations, 2);
          expect(model.requests.map((r) => r.invocationId.value), [
            'bounded-model-1',
            'bounded-model-2',
          ]);
          final events = journalEvents(run.run);
          expect(events.whereType<ModelInvocationStarted>(), hasLength(2));
          expect(events.whereType<ModelInvocationFailed>(), isEmpty);
          expect(
            events.whereType<RunFailed>().single.error,
            same(run.run.failure),
          );
          expect(
            run.run.failure,
            isA<ModelInvocationLimitReached>().having(
              (e) => e.maximum,
              'maximum',
              2,
            ),
          );
          final stored = topology.lifecycle.runActivity(run.run.id)!;
          expect(stored.state, RunState.failed);
          expect(stored.models, hasLength(2));
          expect(tool.executions, 0);

          // The refusal visible to strategy code cannot author host evidence in
          // an otherwise untouched Run.
          final replay = await create('replay', 2);
          execution.onStart = () async {
            execution.host
              ..start()
              ..fail(refusal);
          };
          await replay.start();
          expect(replay.run.failure, same(refusal));
          expect(replay.run.failure, isNot(isA<ModelInvocationLimitReached>()));
        },
      );
    }

    test(
      'availability checks require idle, running strategy authority',
      () async {
        final run = await create('in-flight', 1);
        final host = execution.host;
        await expectLater(host.requireModelInvocationAvailable(), denied);
        final entered = Completer<void>();
        final release = Completer<void>();
        model.beforeSettlement = () {
          entered.complete();
          return release.future;
        };
        execution.onStart = () async {
          await expectLater(host.requireModelInvocationAvailable(), denied);
          host.start();
          final invoking = host.invokeModel(material);
          await entered.future;
          try {
            await expectLater(host.requireModelInvocationAvailable(), denied);
            expect(host.state, RunState.running);
          } finally {
            release.complete();
          }
          await invoking;
          host.complete();
        };
        await run.start();
        expect(run.run.state, RunState.completed);
        expect(model.invocations, 1);
        await expectLater(host.requireModelInvocationAvailable(), denied);
      },
    );

    for (final settlement in [
      null,
      ModelSettlement.refused,
      ModelSettlement.incomplete,
    ]) {
      final terminal = settlement?.name ?? 'failed';
      test('$terminal model invocations consume a slot', () async {
        final error = StateError('Provider failed.');
        model = HostedChatModel(
          settlement: settlement ?? ModelSettlement.completed,
        );
        if (settlement == null) {
          model.beforeSettlement = () async => throw error;
        }
        final run = await create('provider-$terminal', 1);
        execution.onStart = () async {
          final host = execution.host..start();
          final turn = await host.invokeModel(material);
          expect(turn.failure, settlement == null ? same(error) : isNull);
          expect(turn.settlement, settlement);
          await host.invokeModel(material);
        };
        await expectLater(run.start(), denied);
        expect(model.invocations, 1);
        expect(run.run.failure, isA<ModelInvocationLimitReached>());
        expect(run.activity.snapshot.models, hasLength(1));
      });
    }

    for (final continueInference in [true, false]) {
      test(
        'final-slot approval allows tools, ${continueInference ? 'but no further model call' : 'then completion'}',
        () async {
          final run = await create('approval', 1);
          final host = execution.host;
          execution.onStart = () async {
            host.start();
            final turn = await host.invokeModel(material);
            final proposal =
                (turn.output.single as ModelToolProposalOutput).proposal;
            await host.processProposal(tools: turn.tools, proposal: proposal);
          };
          execution.onResume = (resolution) async {
            // Waiting itself does not authorize an exhausted check or fail the Run.
            await expectLater(host.requireModelInvocationAvailable(), denied);
            expect(host.state, RunState.waiting);
            await host.resolveApproval(resolution);
            if (continueInference) await host.invokeModel(material);
            host.complete();
          };
          await run.start();
          expect(run.run.state, RunState.waiting);
          expect(tool.executions, 0);
          final resumed = run.resolveApproval(approvePendingTool(run.run));
          if (continueInference) {
            await expectLater(resumed, denied);
            expect(run.run.failure, isA<ModelInvocationLimitReached>());
          } else {
            await resumed;
            expect(run.run.state, RunState.completed);
          }
          expect(model.invocations, 1);
          expect(tool.executions, 1);
          expect(
            run.activity.snapshot.tools.single.outcome!.disposition,
            ToolOutcomeDisposition.success,
          );
        },
      );
    }

    test(
      'concurrent Sessions and subsequent Runs have fresh ordinals',
      () async {
        final held = await create('held', 1);
        final heldHost = execution.host;
        final entered = Completer<void>();
        final release = Completer<void>();
        execution.onStart = () async {
          heldHost.start();
          await heldHost.invokeModel(material);
          entered.complete();
          await release.future;
          await heldHost.invokeModel(material);
        };
        final refused = expectLater(held.start(), denied);
        await entered.future;
        final other = await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('other'),
        );
        addTearDown(other.lifecycle.close);
        Future<void> completeOne(SessionOrchestrationRun run) async {
          final host = execution.host;
          execution.onStart = () async {
            host.start();
            await host.invokeModel(material);
            host.complete();
          };
          await run.start();
          expect(run.run.state, RunState.completed);
          expect(
            run.activity.snapshot.models.single.id.value,
            '${run.run.id.value}-model-1',
          );
        }

        try {
          await completeOne(
            await create(
              'sibling',
              1,
              otherTopology: other,
              otherSession: other.createSession(strategyId),
            ),
          );
        } finally {
          release.complete();
        }
        await refused;
        final terminal = topology.lifecycle.runActivity(held.run.id)!;
        expect(terminal.state, RunState.failed);
        await completeOne(await create('next', 1));
        expect(model.invocations, 3);
        expect(topology.lifecycle.runActivity(held.run.id), same(terminal));
      },
    );
  });

  group('historical Run evidence', () {
    final strategyId = OrchestrationStrategyId('dev.adele.test.history');
    final extensionId = ExtensionId('dev.adele.test.history.registration');
    late ExtensionRegistry extensions;
    late ExtensionRegistration registration;
    late OrchestrationTestLifecycle topology;
    late Session session;
    late _ScriptedExecution execution;
    Future<void> Function(OrchestrationExecutionHost)? duringMaterialize;

    setUp(() async {
      extensions = ExtensionRegistry();
      duringMaterialize = null;
      registration = extensions.register(
        point: orchestrationStrategyContributions,
        id: extensionId,
        value: OrchestrationStrategyContribution(
          strategyId: strategyId,
          materialize: (context) async {
            await duringMaterialize?.call(context.host);
            return execution = _ScriptedExecution(context.host);
          },
        ),
      );
      addTearDown(registration.close);
      topology = await OrchestrationTestLifecycle.create(
        extensions,
        SessionId('history-session'),
      );
      addTearDown(topology.lifecycle.close);
      session = topology.createSession(strategyId);
    });

    Future<SessionOrchestrationRun> create({bool registerClose = true}) async {
      final result = await createSessionOrchestrationRun(
        maxModelInvocations: 2,
        lifecycle: topology.lifecycle,
        sessionId: session.id,
        runId: RunId('history-current'),
        contextComposer: InferenceContextComposer(extensions),
        model: HostedChatModel(),
        toolCatalog: inspectionToolCatalog(InspectionExecutable()),
        policy: const FixedToolPolicy(ToolPolicyDecision.ask),
      );
      if (registerClose) addTearDown(result.close);
      return result;
    }

    RunRecord retain(
      String id, {
      RunTerminalState state = RunTerminalState.completed,
      SessionId? owner,
      String? text,
    }) {
      final run = AgentRun(id: RunId(id), sessionId: owner ?? session.id)
        ..start();
      if (text != null) {
        final invocationId = ModelInvocationId('$id-model');
        run
          ..record(ModelInvocationStarted(invocationId))
          ..record(
            ModelOutputObserved(
              invocationId: invocationId,
              item: ModelTextOutput(text),
            ),
          )
          ..record(
            ModelInvocationSettled(
              invocationId: invocationId,
              settlement: ModelSettlement.completed,
              incompleteReason: null,
              metadata: ModelTerminalMetadata(),
            ),
          );
      }
      switch (state) {
        case RunTerminalState.completed:
          run.complete();
        case RunTerminalState.failed:
          run.fail(StateError('Previous Run failed.'));
        case RunTerminalState.cancelled:
          run.cancel();
      }
      final record = RunRecord(
        id: run.id,
        sessionId: run.sessionId,
        state: state,
      );
      topology.lifecycle.retainTerminalRun(
        record,
        RunActivityProjection(run).source.snapshot,
      );
      return record;
    }

    Matcher failure(String code) => throwsA(
      isA<HistoricalRunEvidenceFailure>().having(
        (error) => error.code,
        'code',
        code,
      ),
    );

    for (final state in RunTerminalState.values) {
      test('reads retained $state without modifying either Run', () async {
        final record = retain('previous', state: state, text: 'Prior output.');
        final retained = topology.lifecycle.runActivity(record.id)!;
        final run = await create();
        execution.onStart = () async {
          // Admission follows active advancement, even before host.start().
          final evidence = await execution.host.readHistoricalRun(record.id);
          expect(evidence.status, HistoricalRunStatus.terminal);
          expect(evidence.record!.id, record.id);
          expect(evidence.record!.sessionId, session.id);
          expect(evidence.record!.state, state);
          expect(evidence.activity.state.name, state.name);
          expect(evidence.activity.sequence, retained.sequence);
          final output = evidence.activity.models.single.outputs.single;
          expect(
            output.sequence,
            retained.models.single.outputs.single.sequence,
          );
          expect((output.item as ModelTextOutput).content, 'Prior output.');
          expect(evidence.activity.failure?.message, retained.failure?.message);
          expect(run.run.journal.records, isEmpty);
          expect(
            () => evidence.activity.models.clear(),
            throwsUnsupportedError,
          );
          execution.host
            ..start()
            ..complete();
        };
        await run.start();
        expect(run.run.state, RunState.completed);
        expect(topology.lifecycle.runActivity(record.id), same(retained));
      });
    }

    test(
      'unknown, foreign and missing evidence share recoverable failure',
      () async {
        final foreignTopology = await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('foreign-session'),
        );
        addTearDown(foreignTopology.lifecycle.close);
        final foreign = foreignTopology.createSession(strategyId);
        final foreignStore = foreignTopology.lifecycle.store;
        final environment = foreignStore.primaryEnvironmentFor(foreign.taskId)!;
        topology.lifecycle.store.publishRestoredProject(
          project: foreignStore.project(foreignTopology.task.projectId)!,
          tasks: [foreignTopology.task],
          environments: [environment],
          sessions: [foreign],
          authorities: [(foreign.id, environment.id)],
          runRecords: [],
        );
        final foreignRun = retain(
          'foreign',
          owner: foreign.id,
          text: 'Private.',
        );
        final missing = RunRecord(
          id: RunId('missing'),
          sessionId: session.id,
          state: RunTerminalState.completed,
        );
        topology.lifecycle.store.publishTerminalRun(missing);
        final empty = retain('empty');
        final run = await create();
        execution.onStart = () async {
          execution.host.start();
          final messages = <String>[];
          for (final id in [RunId('unknown'), foreignRun.id, missing.id]) {
            try {
              await execution.host.readHistoricalRun(id);
              fail('Unavailable history must not return evidence.');
            } on HistoricalRunEvidenceFailure catch (error) {
              expect(error.code, 'unavailable');
              messages.add(error.message);
            }
            expect(execution.host.state, RunState.running);
          }
          expect(messages.toSet(), hasLength(1));
          final evidence = await execution.host.readHistoricalRun(empty.id);
          expect(evidence.record!.id, empty.id);
          expect(evidence.activity.models, isEmpty);
          expect(evidence.activity.tools, isEmpty);
          execution.host.complete();
        };
        await run.start();
        expect(run.run.state, RunState.completed);
        expect(topology.lifecycle.runActivity(missing.id), isNull);
      },
    );

    test('current ID is rejected before consulting retained records', () async {
      final record = retain('history-current');
      final run = await create();
      execution.onStart = () => expectLater(
        execution.host.readHistoricalRun(record.id),
        failure('current_run'),
      );
      await run.start();
      expect(run.run.state, RunState.created);
      expect(run.run.journal.records, isEmpty);
    });

    test('a current-process checkpoint is not interrupted history', () async {
      final live = await createSessionOrchestrationRun(
        maxModelInvocations: 1,
        lifecycle: topology.lifecycle,
        sessionId: session.id,
        runId: RunId('live-checkpoint'),
        contextComposer: InferenceContextComposer(extensions),
        model: HostedChatModel(),
        toolCatalog: inspectionToolCatalog(InspectionExecutable()),
        policy: const FixedToolPolicy(ToolPolicyDecision.ask),
      );
      addTearDown(live.close);
      final liveExecution = execution;
      liveExecution.onStart = () async {
        liveExecution.host.start();
        topology.lifecycle.checkpointRunActivity(
          session,
          live.activity.snapshot,
        );
        final reader = await create();
        final reading = execution;
        reading.onStart = () async {
          await expectLater(
            reading.host.readHistoricalRun(live.run.id),
            failure('unavailable'),
          );
        };
        await reader.start();
        await reader.close();
        final turn = await liveExecution.host.invokeModel(
          StrategyInferenceMaterial(input: []),
        );
        await liveExecution.host.processProposal(
          tools: turn.tools,
          proposal: (turn.output.single as ModelToolProposalOutput).proposal,
        );
      };
      await live.start();
      expect(live.run.state, RunState.waiting);
      topology.lifecycle.checkpointRunActivity(session, live.activity.snapshot);
      final reader = await create();
      execution.onStart = () => expectLater(
        execution.host.readHistoricalRun(live.run.id),
        failure('unavailable'),
      );
      await reader.start();
      expect(topology.lifecycle.recoveredRun(live.run.id), isNull);
      expect(topology.lifecycle.store.runRecord(live.run.id), isNull);
      expect(live.run.state, RunState.waiting);
      expect(live.activity.snapshot.tools.single.outcome, isNull);
    });

    test(
      'oversized evidence is recoverable without truncation or mutation',
      () async {
        final large = retain(
          'large',
          text: 'x' * HistoricalRunEvidenceLimits.maxBytes,
        );
        final empty = retain('empty');
        final retained = topology.lifecycle.runActivity(large.id);
        final run = await create();
        execution.onStart = () async {
          execution.host.start();
          await expectLater(
            execution.host.readHistoricalRun(large.id),
            failure('result_too_large'),
          );
          expect(execution.host.state, RunState.running);
          expect(
            (await execution.host.readHistoricalRun(empty.id)).record!.id,
            empty.id,
          );
          execution.host.complete();
        };
        await run.start();
        expect(run.run.state, RunState.completed);
        expect(topology.lifecycle.runActivity(large.id), same(retained));
      },
    );

    test(
      'history authority exists only during start and approval resume',
      () async {
        final record = retain('previous');
        final denied = throwsA(isA<InvalidRunOperation>());
        duringMaterialize = (host) =>
            expectLater(host.readHistoricalRun(record.id), denied);
        final run = await create();
        final host = execution.host;
        await expectLater(host.readHistoricalRun(record.id), denied);
        execution.onStart = () async {
          host.start();
          expect(
            (await host.readHistoricalRun(record.id)).record!.id,
            record.id,
          );
          final turn = await host.invokeModel(
            StrategyInferenceMaterial(input: []),
          );
          await host.processProposal(
            tools: turn.tools,
            proposal: (turn.output.single as ModelToolProposalOutput).proposal,
          );
        };
        execution.onResume = (resolution) async {
          expect(host.state, RunState.waiting);
          expect(
            (await host.readHistoricalRun(record.id)).record!.id,
            record.id,
          );
          await host.resolveApproval(resolution);
          expect(
            (await host.readHistoricalRun(record.id)).record!.id,
            record.id,
          );
          host.complete();
          await expectLater(host.readHistoricalRun(record.id), denied);
        };
        execution.onClose = () =>
            expectLater(host.readHistoricalRun(record.id), denied);
        await run.start();
        expect(run.run.state, RunState.waiting);
        await expectLater(host.readHistoricalRun(record.id), denied);
        await run.resolveApproval(approvePendingTool(run.run));
        await expectLater(host.readHistoricalRun(record.id), denied);
        await run.close();
        await expectLater(host.readHistoricalRun(record.id), denied);
      },
    );

    test(
      'cannot read history while another host operation is active',
      () async {
        final record = retain('previous');
        final run = await create();
        execution.onStart = () async {
          execution.host.start();
          final invoking = execution.host.invokeModel(
            StrategyInferenceMaterial(input: []),
          );
          await expectLater(
            execution.host.readHistoricalRun(record.id),
            throwsA(isA<InvalidRunOperation>()),
          );
          await invoking;
          expect(
            (await execution.host.readHistoricalRun(record.id)).record!.id,
            record.id,
          );
          execution.host.complete();
        };
        await run.start();
        expect(run.run.state, RunState.completed);
      },
    );

    test('closed lifecycle cannot grant retained history access', () async {
      final record = retain('previous');
      final run = await create();
      execution.onStart = () async {
        await topology.lifecycle.close();
        expect(topology.lifecycle.runActivity(record.id), isNotNull);
        await expectLater(
          execution.host.readHistoricalRun(record.id),
          throwsStateError,
        );
      };
      await run.start();
      expect(run.run.journal.records, isEmpty);
    });

    test(
      'caught start checkpoint failure remains an admission fence',
      () async {
        final run = await create(registerClose: false);
        Object? checkpointError;
        execution.onStart = () async {
          await topology.lifecycle.close();
          try {
            execution.host.start();
            fail('A closed lifecycle cannot acknowledge Run start.');
          } on StateError catch (error) {
            checkpointError = error;
          }
          expect(execution.host.complete, throwsA(same(checkpointError)));
          expect(
            () => execution.host.fail(StateError('Strategy fallback.')),
            throwsA(same(checkpointError)),
          );
          await expectLater(
            execution.host.invokeModel(StrategyInferenceMaterial(input: [])),
            throwsA(same(checkpointError)),
          );
          // Even swallowing every host error cannot make advancement succeed.
        };
        final cleanupError = StateError('Secondary cleanup failure.');
        execution.onClose = () async => throw cleanupError;
        await expectLater(
          run.start(),
          throwsA(
            predicate<Object>((error) => identical(error, checkpointError)),
          ),
        );
        expect(run.run.state, RunState.running);
        expect(journalEvents(run.run).map((event) => event.runtimeType), [
          RunStarted,
        ]);
        expect(topology.lifecycle.store.runRecord(run.run.id), isNull);
        expect(topology.lifecycle.runActivity(run.run.id), isNull);
        await expectLater(run.close(), throwsA(same(cleanupError)));
      },
    );

    test(
      'matching Session fields cannot replace canonical Session authority',
      () async {
        final record = retain('previous');
        final run = AgentRun(
          id: RunId('direct-current'),
          sessionId: session.id,
        );
        final host = KernelOrchestrationHost(
          maxModelInvocations: 1,
          run: run,
          lifecycle: topology.lifecycle,
          session: Session(
            id: session.id,
            taskId: session.taskId,
            strategyId: session.strategyId,
          ),
          strategy: topology.lifecycle.resolveSessionStrategy(session.id),
          contextComposer: InferenceContextComposer(extensions),
          sourceContextFactory: () => SessionInferenceContextSourceContext(
            session: session,
            runId: run.id,
            environmentRuntime: topology.lifecycle.environmentRuntime,
          ),
          model: HostedChatModel(),
          toolCatalog: inspectionToolCatalog(InspectionExecutable()),
          policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        );
        await expectLater(
          host.readHistoricalRun(record.id),
          throwsArgumentError,
        );
        expect(run.journal.records, isEmpty);
      },
    );

    test(
      'retired strategy cannot read through a replacement binding',
      () async {
        final record = retain('previous');
        final run = await create();
        var replacements = 0;
        execution.onStart = () async {
          execution.host.start();
          await registration.close();
          addTearDown(
            extensions
                .register(
                  point: orchestrationStrategyContributions,
                  id: extensionId,
                  value: OrchestrationStrategyContribution(
                    strategyId: strategyId,
                    materialize: (context) {
                      replacements++;
                      return _ScriptedExecution(context.host);
                    },
                  ),
                )
                .close,
          );
          await expectLater(
            execution.host.readHistoricalRun(record.id),
            throwsA(isA<StaleExtensionBinding>()),
          );
        };
        await expectLater(run.start(), throwsA(isA<StaleExtensionBinding>()));
        expect(run.run.state, RunState.failed);
        expect(replacements, 0);
      },
    );
  });

  test('model-start checkpoint failure precedes provider invocation', () async {
    final fixture = await createHostedChatFixture(ToolPolicyDecision.allow);
    fixture.registerSource(
      ExtensionId('dev.adele.test.checkpoint-before-model'),
      snapshot: (_) async {
        await fixture.lifecycle.close();
        return [];
      },
    );
    await expectLater(fixture.strategy.start(), throwsStateError);
    expect(fixture.model.invocations, 0);
    expect(journalEvents(fixture.run).map((event) => event.runtimeType), [
      RunStarted,
      ModelInvocationStarted,
    ]);
    expect(fixture.run.state, RunState.running);
    expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
  });

  for (final boundary in ['output', 'settlement']) {
    test(
      '$boundary checkpoint failure does not invent model failure',
      () async {
        final fixture = await createHostedChatFixture(ToolPolicyDecision.allow);
        if (boundary == 'output') {
          fixture.model.beforeOutput = fixture.lifecycle.close;
          fixture.model.observations.add(
            ModelTextDeltaObservation('ephemeral'),
          );
        } else {
          fixture.model.beforeSettlement = fixture.lifecycle.close;
        }
        await expectLater(fixture.strategy.start(), throwsStateError);
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(fixture.model.invocations, 1);
        expect(fixture.executable.dispatches, 0);
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationFailed>(),
          isEmpty,
        );
        expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
        expect(
          journalEvents(fixture.run).whereType<ModelOutputObserved>(),
          hasLength(1),
        );
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationSettled>(),
          hasLength(boundary == 'settlement' ? 1 : 0),
        );
        if (boundary == 'output') {
          expect(
            journalEvents(fixture.run).whereType<ModelObservationObserved>(),
            hasLength(1),
          );
          expect(
            fixture.strategy.activity.snapshot.models.single.outputs,
            hasLength(1),
          );
        }
        expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
        expect(fixture.lifecycle.runActivity(fixture.run.id), isNull);
      },
    );
  }

  test(
    'execution-start checkpoint precedes synchronous tool dispatch',
    () async {
      final fixture = await createHostedChatFixture(ToolPolicyDecision.allow);
      fixture.executable.beforeDescribe = () async {
        // The next binding check belongs to startToolExecution, after policy.
        fixture.executable.onValidateBinding = () {
          unawaited(fixture.lifecycle.close());
        };
      };
      Object? checkpointError;
      await expectLater(
        fixture.strategy.start(),
        throwsA(
          predicate<Object>((error) {
            checkpointError = error;
            return error is StateError;
          }),
        ),
      );
      expect(fixture.executable.dispatches, 0);
      expect(fixture.executable.executions, 0);
      expect(journalEvents(fixture.run).last, isA<ToolExecutionStarted>());
      expect(
        journalEvents(fixture.run).whereType<ToolExecutionCompleted>(),
        isEmpty,
      );
      expect(fixture.strategy.lastToolOutcome, isNull);
      expect(fixture.run.state, RunState.running);
      final journal = fixture.run.journal.records;
      await expectLater(
        fixture.strategy.start(),
        throwsA(same(checkpointError)),
      );
      await fixture.strategy.close();
      expect(fixture.run.journal.records, orderedEquals(journal));
      expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
    },
  );

  for (final boundary in ['progress', 'outcome']) {
    test('$boundary checkpoint failure does not invent tool outcome', () async {
      final fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
        progress: [ToolProgress(content: 'Observed.')],
      );
      if (boundary == 'progress') {
        fixture.executable.onDispatch = () {
          unawaited(fixture.lifecycle.close());
        };
      } else {
        fixture.executable.beforeTerminal = fixture.lifecycle.close;
      }
      await expectLater(fixture.strategy.start(), throwsStateError);
      expect(fixture.executable.dispatches, 1);
      expect(fixture.model.invocations, 1);
      expect(fixture.run.state, RunState.running);
      expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
      expect(
        journalEvents(fixture.run).whereType<ToolProgressObserved>(),
        hasLength(1),
      );
      final outcomes = journalEvents(
        fixture.run,
      ).whereType<ToolExecutionCompleted>();
      expect(outcomes, hasLength(boundary == 'outcome' ? 1 : 0));
      if (boundary == 'outcome') {
        expect(
          outcomes.single.outcome.disposition,
          ToolOutcomeDisposition.success,
        );
      } else {
        expect(fixture.strategy.lastToolOutcome, isNull);
      }
      expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
    });
  }

  for (final duringModel in [true, false]) {
    test(
      'primary ${duringModel ? 'model' : 'tool'} error wins checkpoint failure',
      () async {
        final fixture = await createHostedChatFixture(ToolPolicyDecision.allow);
        final primaryError = StateError('Primary execution failure.');
        Future<void> failAfterClose() async {
          await fixture.lifecycle.close();
          throw primaryError;
        }

        if (duringModel) {
          fixture.model.beforeSettlement = failAfterClose;
        } else {
          fixture.executable.beforeTerminal = failAfterClose;
        }
        await expectLater(
          fixture.strategy.start(),
          throwsA(same(primaryError)),
        );
        expect(fixture.run.state, RunState.running);
        expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
        if (duringModel) {
          expect(
            journalEvents(
              fixture.run,
            ).whereType<ModelInvocationFailed>().single.error,
            same(primaryError),
          );
        } else {
          expect(
            journalEvents(
              fixture.run,
            ).whereType<ToolExecutionCompleted>().single.outcome.cause,
            same(primaryError),
          );
        }
        await fixture.strategy.close();
        expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
      },
    );
  }

  test(
    'cutoff during final tool binding check prevents dispatch and late evidence',
    () async {
      final fence = ApplicationExitExecutionFence();
      final fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
        applicationExitFence: fence,
      );
      fixture.executable.beforeDescribe = () async {
        fixture.executable.onValidateBinding =
            fence.interruptForApplicationExit;
      };
      await expectLater(fixture.strategy.start(), throwsA(isA<Exception>()));
      expect(fixture.executable.dispatches, 0);
      expect(fixture.run.state, RunState.running);
      expect(journalEvents(fixture.run).last, isA<ToolPolicyEvaluated>());
      final records = fixture.run.journal.records;
      await fixture.strategy.close();
      expect(fixture.run.journal.records, orderedEquals(records));
      expect(fixture.lifecycle.store.runRecord(fixture.run.id), isNull);
    },
  );

  test(
    'identical calls retain distinct host identities through approval, execution and activity',
    () async {
      final fixture = await HostedChatBatchFixture.create(
        decisions: {1: ToolPolicyDecision.ask},
        proposalCount: 0,
      );
      fixture.model.output
        ..clear()
        ..addAll([
          for (var index = 0; index < 2; index++)
            ModelToolProposalOutput(
              ProviderToolProposal(
                providerCallId: 'identical-provider-call',
                alias: 'step_1',
                arguments: {'step': 1},
              ),
            ),
        ]);
      await fixture.strategy.start();
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.executable.executionContexts, isEmpty);
      await fixture.resolveApproval(true);
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.executable.executionContexts, hasLength(1));
      await fixture.resolveApproval(true);
      expect(fixture.run.state, RunState.completed);

      final tools = fixture.strategy.activity.snapshot.tools;
      expect(tools, hasLength(2));
      expect(tools.map((tool) => tool.id).toSet(), hasLength(2));
      expect(
        tools.map((tool) => tool.canonicalArguments),
        everyElement({'step': 1}),
      );
      for (var index = 0; index < tools.length; index++) {
        final described = fixture.executable.descriptionContexts[index];
        final executed = fixture.executable.executionContexts[index];
        expect(executed, same(described));
        expect(executed.toolInvocationId, tools[index].id.value);
        expect(executed.toolInvocationId, isNot('identical-provider-call'));
        expect(executed.runId, fixture.run.id);
        expect(executed.sessionId, fixture.run.sessionId);
      }
    },
  );

  test(
    'async validation settles before preparation, policy and approval',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.ask,
      );
      final Completer<void> validating = Completer<void>();
      final Completer<CanonicalToolArguments> validation =
          Completer<CanonicalToolArguments>();
      fixture.executable.validator = (_) {
        validating.complete();
        return validation.future;
      };
      int descriptions = 0;
      fixture.executable.beforeDescribe = () async {
        descriptions++;
      };
      final Future<void> starting = fixture.strategy.start();
      await validating.future;
      expect(fixture.strategy.lastToolInvocation, isNull);
      expect(fixture.strategy.activity.snapshot.tools, isEmpty);
      expect(fixture.run.interruptions, isEmpty);
      expect(descriptions, 0);
      expect(fixture.executable.executions, 0);
      final CanonicalToolArguments canonical = CanonicalToolArguments({
        'uri': 'file:///normalized.dart',
      });
      validation.complete(canonical);
      await starting;
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.strategy.lastToolInvocation!.arguments, same(canonical));
      expect(descriptions, 1);
      expect(fixture.executable.executions, 0);
      await fixture.strategy.resolveApproval(approvePendingTool(fixture.run));
      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.executions, 1);
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
    },
  );

  for (final Object error in [
    const FormatException('async local format failure'),
    const ToolArgumentValidationException('async local validation failure'),
    StateError('async validation infrastructure failure'),
  ]) {
    test(
      'async validation preserves orchestration failure boundary: $error',
      () async {
        final HostedChatFixture fixture = await createHostedChatFixture(
          ToolPolicyDecision.allow,
        );
        fixture.executable.validator = (_) =>
            Future<CanonicalToolArguments>.microtask(() => throw error);
        int descriptions = 0;
        fixture.executable.beforeDescribe = () async {
          descriptions++;
        };
        if (error is FormatException) {
          await fixture.strategy.start();
          expect(fixture.run.state, RunState.completed);
          final ToolProposalFailure failure = fixture.model.requests.last.input
              .whereType<SemanticToolProposalFailureInput>()
              .single
              .failure;
          expect(failure.kind, ToolProposalFailureKind.invalidArguments);
          expect(failure.message, error.message);
          expect(failure.cause, same(error));
        } else {
          await expectLater(fixture.strategy.start(), throwsA(same(error)));
          expect(fixture.run.state, RunState.failed);
          expect(fixture.run.failure, same(error));
          expect(fixture.model.invocations, 1);
          expect(
            fixture.run.journal.records
                .map((record) => record.event)
                .whereType<ToolProposalRejected>(),
            isEmpty,
          );
        }
        expect(fixture.strategy.lastToolInvocation, isNull);
        expect(descriptions, 0);
        expect(fixture.executable.executions, 0);
      },
    );
  }

  test(
    'strategy retirement during validation prevents effect preflight',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
      );
      fixture.executable.validator = (arguments) async {
        await fixture.strategyRegistration.close();
        return CanonicalToolArguments(arguments);
      };
      int descriptions = 0;
      fixture.executable.beforeDescribe = () async {
        descriptions++;
      };
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<StaleExtensionBinding>()),
      );
      expect(fixture.run.state, RunState.failed);
      expect(fixture.strategy.lastToolInvocation, isNull);
      expect(descriptions, 0);
      expect(fixture.executable.executions, 0);
    },
  );

  test(
    'activity is live through held model, preflight, approval and tool progress',
    () async {
      final ToolProgress progress = ToolProgress(
        kind: ToolProgressKind.stdout,
        content: 'live output',
      );
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.ask,
        progress: [progress],
      );
      final RunActivitySource source = fixture.strategy.activity;
      final RunActivitySnapshot initial = source.snapshot;
      expect(initial.runId, fixture.run.id);
      expect(initial.sessionId, fixture.run.sessionId);
      expect(initial.state, RunState.created);
      expect(fixture.strategy.activity, same(source));
      expect(source, isNot(isA<KernelOrchestrationHost>()));
      expect(source, isNot(isA<SessionOrchestrationRun>()));
      expect(source, isNot(isA<AgentRun>()));
      expect(
        () => (source as dynamic).fail(StateError('no authority')),
        throwsNoSuchMethodError,
      );
      final Completer<void> modelHeld = Completer<void>();
      final Completer<void> releaseModel = Completer<void>();
      final Completer<void> preflightHeld = Completer<void>();
      final Completer<void> releasePreflight = Completer<void>();
      final Completer<void> toolHeld = Completer<void>();
      final Completer<void> releaseTool = Completer<void>();
      fixture.model.beforeSettlement = () async {
        if (fixture.model.invocations == 1) {
          modelHeld.complete();
          await releaseModel.future;
        }
      };
      fixture.executable.beforeDescribe = () async {
        preflightHeld.complete();
        await releasePreflight.future;
      };
      fixture.executable.beforeTerminal = () async {
        toolHeld.complete();
        await releaseTool.future;
      };
      final Map<String, Object?> hostData = {
        'nested': <Object?>[
          {'result': 'retained'},
        ],
      };
      fixture.executable.outcome = ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Inspected.',
        hostData: hostData,
        hostDiagnostic: 'private diagnostic',
        cause: StateError('private cause'),
      );
      (hostData['nested']! as List<Object?>).clear();
      int notifications = 0;
      final List<Object> observerErrors = [];
      late StreamSubscription<void> broken;
      runZonedGuarded(() {
        broken = source.changes.listen((_) => throw StateError('observer'));
      }, (Object error, StackTrace stack) => observerErrors.add(error));
      final StreamSubscription<void> healthy = source.changes.listen((_) {
        notifications++;
        expect(source.snapshot.runId, fixture.run.id);
      });
      final Future<void> starting = fixture.strategy.start();
      await modelHeld.future;
      final RunActivitySnapshot modelSnapshot = source.snapshot;
      expect(
        modelSnapshot.models.single.id,
        same(fixture.model.requests.single.invocationId),
      );
      expect(modelSnapshot.models.single.startSequence, 2);
      expect(modelSnapshot.models.single.outputs.single.sequence, 3);
      expect(modelSnapshot.models.single.terminalSequence, isNull);
      expect(modelSnapshot.tools, isEmpty);
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      releaseModel.complete();
      await preflightHeld.future;
      final RunActivitySnapshot prepared = source.snapshot;
      expect(prepared.models.single.settlement, ModelSettlement.completed);
      expect(
        prepared.tools.single.id,
        same(fixture.strategy.lastToolInvocation!.id),
      );
      expect(prepared.tools.single.effects, isNull);
      expect(
        prepared.tools.single.changes.single.kind,
        ToolActivityKind.prepared,
      );
      releasePreflight.complete();
      await starting;
      final RunActivitySnapshot waiting = source.snapshot;
      final ToolInvocationActivity pending = waiting.tools.single;
      expect(waiting.state, RunState.waiting);
      expect(pending.modelInvocationId, prepared.models.single.id);
      expect(pending.proposalSequence, 3);
      expect(pending.effects!.summary, 'Inspect.');
      expect(pending.changes.map((c) => c.kind), [
        ToolActivityKind.prepared,
        ToolActivityKind.policyEvaluated,
        ToolActivityKind.approvalRequested,
      ]);
      expect(pending.changes[1].policyDecision, ToolActivityPolicyDecision.ask);
      expect(
        pending.changes.last.interruptionId,
        fixture.run.interruptions.keys.single,
      );
      expect(pending.outcome, isNull);
      final Future<void> resuming = fixture.strategy.resolveApproval(
        approvePendingTool(fixture.run),
      );
      await toolHeld.future;
      final RunActivitySnapshot executing = source.snapshot;
      final ToolInvocationActivity active = executing.tools.single;
      expect(active.id, same(pending.id));
      expect(active.preparedSequence, pending.preparedSequence);
      expect(active.changes.map((c) => c.kind), [
        ...pending.changes.map((c) => c.kind),
        ToolActivityKind.approvalResolved,
        ToolActivityKind.executionStarted,
        ToolActivityKind.progress,
      ]);
      expect(active.changes[3].approved, isTrue);
      expect(active.changes.last.progress, same(progress));
      expect(active.outcome, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(notifications, greaterThan(0));
      expect(observerErrors, isNotEmpty);
      await broken.cancel();
      await healthy.cancel();
      final int detachedNotifications = notifications;
      releaseTool.complete();
      await resuming;
      await Future<void>.delayed(Duration.zero);
      final RunActivitySnapshot finalSnapshot = source.snapshot;
      final ToolInvocationActivity completed = finalSnapshot.tools.single;
      expect(notifications, detachedNotifications);
      expect(finalSnapshot.state, RunState.completed);
      expect(finalSnapshot.failure, isNull);
      expect(finalSnapshot.models, hasLength(2));
      expect(
        finalSnapshot.models.last.outputs.single.item,
        isA<ModelTextOutput>(),
      );
      expect(completed.id, same(pending.id));
      expect(completed.changes.last.outcome, same(completed.outcome));
      expect(completed.outcome!.hostData['nested'], [
        {'result': 'retained'},
      ]);
      expect(
        () => (completed.outcome!.hostData['nested']! as List<Object?>).clear(),
        throwsUnsupportedError,
      );
      expect(
        () => completed.canonicalArguments.clear(),
        throwsUnsupportedError,
      );
      expect(() => completed.effects!.targets.clear(), throwsUnsupportedError);
      expect(
        () => (completed.outcome as dynamic).hostDiagnostic,
        throwsNoSuchMethodError,
      );
      expect(
        () => (completed.outcome as dynamic).cause,
        throwsNoSuchMethodError,
      );
      expect(finalSnapshot.lifecycle.map((e) => e.state), [
        RunState.running,
        RunState.waiting,
        RunState.running,
        RunState.completed,
      ]);
      expect(initial.models, isEmpty);
      expect(modelSnapshot.models.single.terminalSequence, isNull);
      expect(prepared.tools.single.effects, isNull);
      expect(waiting.tools.single.changes, hasLength(3));
      expect(executing.tools.single.outcome, isNull);
      expect(source.snapshot, same(finalSnapshot));
    },
  );

  test(
    'two same-object proposals and another model preserve exact occurrence origins',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(proposalCount: 2);
      final ModelToolProposalOutput first =
          fixture.model.output[1] as ModelToolProposalOutput;
      // Even identical proposal objects and provider call IDs have distinct output occurrences.
      fixture.model.output[3] = ModelToolProposalOutput(
        first.proposal,
        providerItemId: 'second-occurrence',
      );
      fixture.model.secondOutput = [
        ModelToolProposalOutput(first.proposal, providerItemId: 'next-model'),
      ];
      await fixture.strategy.start();
      final RunActivitySnapshot snapshot = fixture.strategy.activity.snapshot;
      expect(snapshot.state, RunState.completed);
      expect(snapshot.models, hasLength(3));
      expect(snapshot.tools, hasLength(3));
      final List<ExecutionEventRecord> records = fixture.run.journal.records;
      final List<ExecutionEventRecord> proposals = records
          .where(
            (r) =>
                r.event is ModelOutputObserved &&
                (r.event as ModelOutputObserved).item
                    is ModelToolProposalOutput,
          )
          .toList();
      expect(proposals, hasLength(3));
      for (int i = 0; i < snapshot.models.length; i++) {
        final ModelInvocationActivity model = snapshot.models[i];
        expect(model.id, same(fixture.model.requests[i].invocationId));
        expect(
          model.startSequence,
          records
              .singleWhere(
                (r) =>
                    r.event is ModelInvocationStarted &&
                    (r.event as ModelInvocationStarted).invocationId ==
                        model.id,
              )
              .sequence,
        );
        final List<ExecutionEventRecord> outputs = records
            .where(
              (r) =>
                  r.event is ModelOutputObserved &&
                  (r.event as ModelOutputObserved).invocationId == model.id,
            )
            .toList();
        expect(
          model.outputs.map((o) => o.sequence),
          outputs.map((r) => r.sequence),
        );
        for (int j = 0; j < outputs.length; j++) {
          expect(
            model.outputs[j].item,
            same((outputs[j].event as ModelOutputObserved).item),
          );
        }
      }
      for (int i = 0; i < snapshot.tools.length; i++) {
        final ToolInvocationActivity tool = snapshot.tools[i];
        expect(
          tool.modelInvocationId,
          same((proposals[i].event as ModelOutputObserved).invocationId),
        );
        expect(tool.proposalSequence, proposals[i].sequence);
        expect(tool.providerCallId, first.proposal.providerCallId);
        expect(
          tool.id,
          same(
            records
                .where((r) => r.event is ToolInvocationPrepared)
                .map((r) => (r.event as ToolInvocationPrepared).invocation.id)
                .elementAt(i),
          ),
        );
      }
      expect(
        snapshot.tools.take(2).map((t) => t.modelInvocationId),
        everyElement(snapshot.models.first.id),
      );
      expect(snapshot.tools.last.modelInvocationId, snapshot.models[1].id);
      expect(snapshot.models.last.outputs.single.item, isA<ModelTextOutput>());
      expect(
        snapshot.models.first.outputs.first.item,
        isA<ModelNativeOutput>(),
      );
    },
  );

  test(
    'journals live structured progress before terminal continuation',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
        progress: <ToolProgress>[
          ToolProgress(kind: ToolProgressKind.stdout, content: 'out'),
          ToolProgress(kind: ToolProgressKind.stderr, content: '\n'),
        ],
      );

      await fixture.strategy.start();

      final List<ToolProgressObserved> progress = fixture.run.journal.records
          .map((ExecutionEventRecord record) => record.event)
          .whereType<ToolProgressObserved>()
          .toList(growable: false);
      expect(
        progress.map((ToolProgressObserved event) => event.progress.kind),
        <ToolProgressKind>[ToolProgressKind.stdout, ToolProgressKind.stderr],
      );
      expect(
        progress.map((ToolProgressObserved event) => event.progress.content),
        <String>['out', '\n'],
      );
      expect(fixture.run.state, RunState.completed);
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
    },
  );

  test(
    'opaque snapshots reject cross-run, forged, wrong-turn and duplicate proposals',
    () async {
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      addTearDown(chat.activate(extensions).close);
      final OrchestrationTestLifecycle topology =
          await OrchestrationTestLifecycle.create(
            extensions,
            SessionId('snapshot-session'),
          );
      final Session session = topology.createSession(chatStrategyId);
      final InspectionExecutable executable = InspectionExecutable();
      final ToolCatalog catalog = inspectionToolCatalog(executable);
      final HostedChatModel model = HostedChatModel();
      KernelOrchestrationHost host(AgentRun run) => KernelOrchestrationHost(
        maxModelInvocations: 2,
        run: run,
        lifecycle: topology.lifecycle,
        session: session,
        strategy: topology.lifecycle.resolveSessionStrategy(session.id),
        contextComposer: InferenceContextComposer(extensions),
        sourceContextFactory: () => SessionInferenceContextSourceContext(
          session: session,
          runId: run.id,
          environmentRuntime: topology.lifecycle.environmentRuntime,
        ),
        model: model,
        toolCatalog: catalog,
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
      );
      final AgentRun firstRun = AgentRun(
        id: RunId('snapshot-a'),
        sessionId: session.id,
      );
      final AgentRun secondRun = AgentRun(
        id: RunId('snapshot-b'),
        sessionId: session.id,
      );
      final KernelOrchestrationHost first = host(firstRun)..start();
      final KernelOrchestrationHost second = host(secondRun)..start();
      final StrategyInferenceMaterial material = StrategyInferenceMaterial(
        instructions: ' \tHost owns tools and invocation IDs.\r\n\n',
        input: <SemanticModelInputItem>[
          SemanticMessageInput(
            role: SemanticMessageRole.user,
            content: 'Inspect.',
          ),
          SemanticNativeInput(
            providerNativeMetadata: ModelNativeEnvelope(
              kind: 'untrusted-inference-material',
              compatibility: const <String, Object?>{},
              data: const <String, Object?>{
                'invocationId': 'replacement-model',
                'tools': <Object?>[],
              },
            ),
          ),
        ],
      );
      final StrategyModelTurn turn = await first.invokeModel(material);
      final MaterializedToolSet originalTools = model.requests.single.tools;
      final ProviderToolProposal proposal = turn.output
          .whereType<ModelToolProposalOutput>()
          .single
          .proposal;
      final StrategyModelTurn later = await first.invokeModel(material);
      final ProviderToolProposal laterProposal = later.output
          .whereType<ModelToolProposalOutput>()
          .single
          .proposal;
      final ProviderToolProposal forged = ProviderToolProposal(
        providerCallId: proposal.providerCallId,
        alias: proposal.alias,
        arguments: proposal.arguments,
      );

      expect(
        model.requests.map(
          (SemanticModelRequest request) => request.invocationId.value,
        ),
        <String>['snapshot-a-model-1', 'snapshot-a-model-2'],
      );
      expect(model.requests.first.instructions, material.instructions);
      expect(model.requests.first.input, orderedEquals(material.input));
      for (final SemanticModelRequest request in model.requests) {
        expect(
          utf8.encode(request.instructions),
          orderedEquals(utf8.encode(material.instructions)),
        );
        expect(request.context.instructionGroups, hasLength(1));
        expect(
          request.context.instructionGroups.single,
          isA<StrategyInstructionGroup>().having(
            (StrategyInstructionGroup group) => group.instructions,
            'verbatim strategy instructions',
            material.instructions,
          ),
        );
        expect(request.context.sourceResults, isEmpty);
        expect(request.input, same(request.context.input));
        expect(request.input, hasLength(material.input.length));
        for (int index = 0; index < material.input.length; index++) {
          expect(request.input[index], same(material.input[index]));
        }
      }
      expect(model.requests.first.tools, same(originalTools));
      expect(originalTools.tools, hasLength(1));
      expect(
        originalTools.byAlias('inspect_resource')!.executable,
        same(executable),
      );
      expect(turn.settlement, ModelSettlement.completed);
      expect(turn.metadata!.effectiveModel, 'fixture-v1');
      expect(turn.failure, isNull);
      expect(model.requests.last.tools, isNot(same(originalTools)));
      expect(turn.tools, isNot(isA<MaterializedToolSet>()));
      expect(turn.tools, isNot(same(later.tools)));
      for (final ({
            KernelOrchestrationHost host,
            StrategyToolSnapshot tools,
            ProviderToolProposal proposal,
          })
          attempt
          in [
            (host: second, tools: turn.tools, proposal: proposal),
            (host: first, tools: _ForgedToolSnapshot(), proposal: proposal),
            (host: first, tools: turn.tools, proposal: forged),
            (host: first, tools: later.tools, proposal: proposal),
            (host: first, tools: turn.tools, proposal: laterProposal),
          ]) {
        await expectLater(
          attempt.host.processProposal(
            tools: attempt.tools,
            proposal: attempt.proposal,
          ),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(firstRun.state, RunState.running);
        expect(secondRun.state, RunState.running);
        expect(executable.executions, 0);
        expect(
          journalEvents(firstRun).whereType<ToolInvocationPrepared>(),
          isEmpty,
        );
        expect(
          journalEvents(secondRun).whereType<ToolInvocationPrepared>(),
          isEmpty,
        );
      }

      catalog.remove(ToolId('dev.adele.tool.resource-inspection'));
      final StrategyToolResult result = await first.processProposal(
        tools: turn.tools,
        proposal: proposal,
      );
      expect(result, isA<StrategyToolContinuation>());
      final ToolInvocation invocation = journalEvents(
        firstRun,
      ).whereType<ToolInvocationPrepared>().single.invocation;
      expect(invocation.id.value, 'snapshot-a-tool-1');
      expect(invocation.proposal, same(proposal));
      expect(invocation.tool, same(originalTools.byAlias(proposal.alias)));
      expect(invocation.context.runId, first.id);
      expect(invocation.context.sessionId, session.id);
      expect(executable.executions, 1);
      final int records = firstRun.journal.records.length;
      await expectLater(
        first.processProposal(tools: turn.tools, proposal: proposal),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(firstRun.journal.records, hasLength(records));
      expect(executable.executions, 1);
      expect(
        journalEvents(firstRun).whereType<ToolExecutionStarted>(),
        hasLength(1),
      );
      expect(
        journalEvents(secondRun).whereType<ToolExecutionStarted>(),
        isEmpty,
      );
      final ToolInvocationActivity activity =
          first.activity.snapshot.tools.single;
      expect(activity.modelInvocationId, model.requests.first.invocationId);
      expect(
        activity.modelInvocationId,
        isNot(model.requests.last.invocationId),
      );
      expect(
        activity.proposalSequence,
        first.activity.snapshot.models.first.outputs
            .where((o) => o.item is ModelToolProposalOutput)
            .single
            .sequence,
      );
    },
  );

  for (final failure in ['capture', 'materialization', 'exit during capture']) {
    test('unpublished Run releases occupancy after $failure', () async {
      final extensions = ExtensionRegistry();
      final strategyId = OrchestrationStrategyId('dev.adele.test.capture');
      final calls = <String>[];
      OrchestrationExecutionHost? unpublishedHost;
      final materializationError = StateError('Materialization failed.');
      addTearDown(
        extensions
            .register(
              point: orchestrationStrategyContributions,
              id: ExtensionId('dev.adele.test.capture.strategy'),
              value: OrchestrationStrategyContribution(
                strategyId: strategyId,
                materialize: (context) {
                  calls.add('materialize');
                  unpublishedHost = context.host;
                  if (failure == 'materialization') throw materializationError;
                  return _CompletingExecution(context.host, calls);
                },
              ),
            )
            .close,
      );
      final topology = await OrchestrationTestLifecycle.create(
        extensions,
        SessionId('capture-session'),
      );
      addTearDown(topology.lifecycle.close);
      final session = topology.createSession(strategyId);
      final entered = Completer<void>();
      final release = Completer<List<InferenceContextMaterial>>();
      addTearDown(
        extensions
            .register(
              point: inferenceContextSources,
              id: ExtensionId('dev.adele.test.capture.source'),
              value: InferenceContextSourceContribution.runBound(
                failureMode: InferenceContextFailureMode.required,
                captureRun: (_, _) {
                  entered.complete();
                  return release.future;
                },
              ),
            )
            .close,
      );
      final fence = ApplicationExitExecutionFence();
      final runId = RunId('unpublished');
      final model = HostedChatModel();
      final pending = createSessionOrchestrationRun(
        maxModelInvocations: 1,
        lifecycle: topology.lifecycle,
        sessionId: session.id,
        runId: runId,
        contextComposer: InferenceContextComposer(extensions),
        model: model,
        toolCatalog: inspectionToolCatalog(InspectionExecutable()),
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        applicationExitFence: fence,
        onMaterializationAttempt: () => calls.add('attempt'),
      );
      await entered.future;
      expect(topology.lifecycle.hasSessionExecution(session), isTrue);
      final failed = expectLater(
        pending,
        throwsA(switch (failure) {
          'materialization' => same(materializationError),
          'capture' => isA<InferenceContextSourceFailed>(),
          _ => isA<Exception>(),
        }),
      );
      if (failure == 'exit during capture') {
        fence.interruptForApplicationExit();
        release.complete([
          InferenceInstructionMaterial(key: 'note', text: 'late'),
        ]);
      } else if (failure == 'materialization') {
        release.complete([
          InferenceInstructionMaterial(key: 'note', text: 'captured'),
        ]);
      } else {
        release.completeError(StateError('Capture failed.'));
      }
      await failed;
      if (failure == 'materialization') {
        expect(calls, ['attempt', 'materialize']);
        expect(unpublishedHost!.start, throwsA(isA<InvalidRunOperation>()));
      } else {
        expect(calls, isEmpty);
      }
      expect(model.requests, isEmpty);
      expect(topology.lifecycle.hasSessionExecution(session), isFalse);
      expect(topology.lifecycle.store.runRecord(runId), isNull);
    });
  }

  test(
    'required source failure fails Chat before any model invocation',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.allow,
      );
      final ExtensionId sourceId = ExtensionId(
        'dev.adele.test.context.required',
      );
      final StateError failure = StateError('Required source unavailable.');
      final StackTrace stackTrace = StackTrace.current;
      fixture.registerSource(
        sourceId,
        snapshot: (InferenceContextSourceContext context) async {
          Error.throwWithStackTrace(failure, stackTrace);
        },
      );

      await expectLater(
        fixture.strategy.start(),
        throwsA(
          isA<InferenceContextSourceFailed>()
              .having(
                (InferenceContextSourceFailed error) => error.sourceId,
                'source',
                sourceId,
              )
              .having(
                (InferenceContextSourceFailed error) => error.cause,
                'cause',
                same(failure),
              )
              .having(
                (InferenceContextSourceFailed error) =>
                    error.stackTrace.toString(),
                'source stack',
                stackTrace.toString(),
              ),
        ),
      );

      _expectContextPreparationFailed(fixture);
    },
  );

  for (final InferenceContextFailureMode mode
      in InferenceContextFailureMode.values) {
    for (final bool duplicate in <bool>[true, false]) {
      test(
        '$mode ${duplicate ? 'duplicate keys' : 'lazy invalid material'} rejects the whole source',
        () async {
          final HostedChatFixture fixture = await createHostedChatFixture(
            ToolPolicyDecision.allow,
            instructions: 'Strategy only.',
          );
          final ExtensionId sourceId = ExtensionId(
            'dev.adele.test.context.invalid',
          );
          final ExtensionId goodId = ExtensionId(
            'dev.adele.test.context.valid',
          );
          int yielded = 0;
          Iterable<InferenceContextMaterial> invalid() sync* {
            yielded++;
            yield InferenceInstructionMaterial(
              key: 'first',
              text: 'Partial material.',
            );
            yielded++;
            yield InferenceInstructionMaterial(
              key: duplicate ? 'first' : ' ',
              text: 'Invalid material.',
            );
          }

          fixture.registerSource(
            sourceId,
            failureMode: mode,
            snapshot: (InferenceContextSourceContext context) async =>
                invalid(),
          );
          fixture.registerSource(
            goodId,
            snapshot: (InferenceContextSourceContext context) async =>
                <InferenceContextMaterial>[
                  InferenceInstructionMaterial(
                    key: 'first',
                    text: 'Unaffected source.',
                  ),
                ],
          );

          if (mode == InferenceContextFailureMode.required) {
            await expectLater(
              fixture.strategy.start(),
              throwsA(
                isA<InferenceContextSourceFailed>()
                    .having(
                      (InferenceContextSourceFailed error) => error.sourceId,
                      'invalid source',
                      sourceId,
                    )
                    .having(
                      (InferenceContextSourceFailed error) => error.cause,
                      'invalid material',
                      isA<FormatException>(),
                    ),
              ),
            );
            expect(yielded, 2);
            _expectContextPreparationFailed(fixture);
          } else {
            await fixture.strategy.start();
            expect(fixture.run.state, RunState.completed);
            expect(fixture.model.requests, hasLength(2));
            expect(yielded, 4);
            for (final SemanticModelRequest request in fixture.model.requests) {
              final SourceInstructionGroup group = request
                  .context
                  .instructionGroups
                  .whereType<SourceInstructionGroup>()
                  .single;
              expect(group.sourceId, goodId);
              expect(group.materials.single.text, 'Unaffected source.');
              expect(request.instructions, contains('Unaffected source.'));
              expect(
                request.instructions,
                isNot(contains('Partial material.')),
              );
              expect(
                request.instructions,
                isNot(contains('Invalid material.')),
              );
              expect(request.context.sourceResults, hasLength(2));
              final InferenceContextSourceResult omitted =
                  request.context.sourceResults.first;
              expect(omitted.sourceId, sourceId);
              expect(omitted.status, InferenceContextSourceStatus.omitted);
              expect(omitted.materials, isEmpty);
              expect(omitted.failure!.sourceId, sourceId);
              expect(omitted.failure!.cause, isA<FormatException>());
              expect(
                request.context.sourceResults.last.status,
                InferenceContextSourceStatus.contributed,
              );
            }
            expect(fixture.model.sawCorrelatedContinuation, isTrue);
            expect(fixture.executable.executions, 1);
            expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
            expect(
              journalEvents(fixture.run).whereType<ModelInvocationFailed>(),
              isEmpty,
            );
          }
        },
      );
    }
  }

  for (final InferenceContextFailureMode mode
      in InferenceContextFailureMode.values) {
    test(
      '$mode pending source retirement never accepts A or calls replacement B in the same inference',
      () async {
        const String instructions = 'Canonical Chat instructions.';
        final HostedChatFixture fixture = await createHostedChatFixture(
          ToolPolicyDecision.allow,
          instructions: instructions,
          proposalBeforeText: true,
        );
        final ExtensionId sourceId = ExtensionId(
          'dev.adele.test.context.replace',
        );
        final Completer<void> captureStarted = Completer<void>();
        final Completer<void> releaseCapture = Completer<void>();
        final Completer<void> modelStarted = Completer<void>();
        final Completer<void> releaseModel = Completer<void>();
        final List<InferenceContextSourceContext> contexts =
            <InferenceContextSourceContext>[];
        final ChatEntry originalUser = fixture.history
            .snapshot()
            .entries
            .single;
        int callsA = 0;
        int callsB = 0;
        final ExtensionRegistration generationA = fixture.registerSource(
          sourceId,
          failureMode: mode,
          snapshot: (InferenceContextSourceContext context) async {
            callsA++;
            contexts.add(context);
            captureStarted.complete();
            await releaseCapture.future;
            return <InferenceContextMaterial>[
              InferenceInstructionMaterial(
                key: 'state',
                text: 'Retired A.',
                revision: 'a',
              ),
            ];
          },
        );
        fixture.model.beforeSettlement = () async {
          if (fixture.model.invocations != 1) return;
          modelStarted.complete();
          await releaseModel.future;
        };
        final Future<void> running = fixture.strategy.start();
        final Future<void> finished =
            mode == InferenceContextFailureMode.required
            ? expectLater(
                running,
                throwsA(
                  isA<InferenceContextSourceFailed>()
                      .having(
                        (InferenceContextSourceFailed error) => error.sourceId,
                        'retired source',
                        sourceId,
                      )
                      .having(
                        (InferenceContextSourceFailed error) => error.cause,
                        'retirement',
                        isA<StaleExtensionBinding>().having(
                          (StaleExtensionBinding error) => error.id,
                          'generation A',
                          sourceId,
                        ),
                      ),
                ),
              )
            : running;
        await captureStarted.future;
        expect(fixture.model.requests, isEmpty);
        expect(journalEvents(fixture.run).single, isA<RunStarted>());
        await generationA.close();
        fixture.registerSource(
          sourceId,
          failureMode: mode,
          snapshot: (InferenceContextSourceContext context) async {
            callsB++;
            contexts.add(context);
            return <InferenceContextMaterial>[
              InferenceInstructionMaterial(
                key: 'state',
                text: 'Fresh B.',
                revision: 'b',
              ),
            ];
          },
        );
        expect(callsA, 1);
        expect(callsB, 0);
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        releaseCapture.complete();

        if (mode == InferenceContextFailureMode.required) {
          await finished;
          _expectContextPreparationFailed(fixture);
          expect(callsB, 0);
        } else {
          await modelStarted.future;
          expect(callsA, 1);
          expect(callsB, 0);
          final SemanticModelRequest first = fixture.model.requests.single;
          final InferenceContextSnapshot frozen = first.context;
          final InferenceContextSourceResult omitted =
              frozen.sourceResults.single;
          expect(omitted.sourceId, sourceId);
          expect(omitted.status, InferenceContextSourceStatus.omitted);
          expect(omitted.materials, isEmpty);
          expect(omitted.failure!.cause, isA<StaleExtensionBinding>());
          expect(
            frozen.instructionGroups.whereType<SourceInstructionGroup>(),
            isEmpty,
          );
          expect(
            first.instructions,
            '$chatToolNarrationGuidance\n\n$instructions',
          );
          expect(fixture.history.snapshot().entries.single, same(originalUser));
          releaseModel.complete();
          await finished;

          expect(fixture.run.state, RunState.completed);
          expect(fixture.model.requests, hasLength(2));
          expect(callsA, 1);
          expect(callsB, 1);
          final SemanticModelRequest next = fixture.model.requests.last;
          expect(next.context, isNot(same(frozen)));
          final SourceInstructionGroup replacement = next
              .context
              .instructionGroups
              .whereType<SourceInstructionGroup>()
              .single;
          expect(replacement.sourceId, sourceId);
          expect(replacement.materials.single.key, 'state');
          expect(replacement.materials.single.text, 'Fresh B.');
          expect(replacement.materials.single.revision, 'b');
          expect(
            next.context.sourceResults.single.status,
            InferenceContextSourceStatus.contributed,
          );
          expect(next.context.sourceResults.single.failure, isNull);
          expect(
            next.instructions,
            '$chatToolNarrationGuidance\n\n$instructions\n\nFresh B.',
          );
          expect(next.instructions, renderInferenceInstructions(next.context));
          expect(first.context, same(frozen));
          expect(
            first.instructions,
            '$chatToolNarrationGuidance\n\n$instructions',
          );
          expect(first.context.sourceResults.single, same(omitted));
          expect(next.input, same(next.context.input));
          expect(
            next.input.map((SemanticModelInputItem item) => item.runtimeType),
            <Type>[
              SemanticMessageInput,
              SemanticToolProposalInput,
              SemanticMessageInput,
              SemanticToolOutcomeInput,
            ],
          );
          expect(
            (next.input[0] as SemanticMessageInput).role,
            SemanticMessageRole.user,
          );
          expect(
            (next.input[0] as SemanticMessageInput).content,
            originalUser.content,
          );
          final ProviderToolProposal proposal =
              (journalEvents(
                        fixture.run,
                      ).whereType<ModelOutputObserved>().first.item
                      as ModelToolProposalOutput)
                  .proposal;
          expect(
            (next.input[1] as SemanticToolProposalInput).proposal,
            same(proposal),
          );
          expect(
            (next.input[2] as SemanticMessageInput).role,
            SemanticMessageRole.assistant,
          );
          expect(
            (next.input[2] as SemanticMessageInput).content,
            'Text after proposal.',
          );
          final SemanticToolOutcomeInput outcome =
              next.input[3] as SemanticToolOutcomeInput;
          expect(outcome.providerCallId, proposal.providerCallId);
          expect(outcome.outcome, same(fixture.strategy.lastToolOutcome));
          expect(outcome.outcome.modelContent, 'Inspected.');
          expect(
            fixture.strategy.lastToolInvocation!.tool,
            same(first.tools.byAlias('inspect_resource')),
          );
          expect(next.tools, isNot(same(first.tools)));
          expect(
            next.tools.byAlias('inspect_resource')!.executable,
            same(fixture.executable),
          );
          expect(fixture.model.sawCorrelatedContinuation, isTrue);
          expect(fixture.model.sawPreservedOutputOrder, isTrue);
          expect(fixture.executable.executions, 1);
          expect(fixture.history.snapshot().entries.first, same(originalUser));
          expect(
            fixture.history.snapshot().entries.map(
              (ChatEntry entry) => entry.content,
            ),
            <String>['Inspect.', 'Complete.'],
          );
          expect(
            journalEvents(fixture.run).whereType<ModelInvocationStarted>(),
            hasLength(2),
          );
          expect(
            journalEvents(fixture.run).whereType<ModelInvocationSettled>(),
            hasLength(2),
          );
          expect(
            journalEvents(fixture.run).whereType<ModelInvocationFailed>(),
            isEmpty,
          );
          expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
          expect(contexts.last, isNot(same(contexts.first)));
        }
        expect(fixture.history.instructions, instructions);
        for (final InferenceContextSourceContext context in contexts) {
          expect(context.session, same(fixture.session));
          expect(context.runId, fixture.run.id);
        }
      },
    );

    test(
      '$mode source retirement after frozen capture does not fail the held invocation',
      () async {
        final HostedChatFixture fixture = await createHostedChatFixture(
          ToolPolicyDecision.allow,
        );
        final ExtensionId sourceId = ExtensionId(
          'dev.adele.test.context.frozen',
        );
        final List<InferenceContextMaterial> supplied =
            <InferenceContextMaterial>[
              InferenceInstructionMaterial(
                key: 'frozen',
                text: 'Captured once.',
                revision: 'v1',
              ),
            ];
        int captures = 0;
        int replacementCaptures = 0;
        final ExtensionRegistration registration = fixture.registerSource(
          sourceId,
          failureMode: mode,
          snapshot: (InferenceContextSourceContext context) async {
            captures++;
            return supplied;
          },
        );
        final Completer<void> modelStarted = Completer<void>();
        final Completer<void> releaseModel = Completer<void>();
        fixture.model.beforeSettlement = () async {
          if (fixture.model.invocations != 1) return;
          modelStarted.complete();
          await releaseModel.future;
        };
        final Future<void> running = fixture.strategy.start();
        await modelStarted.future;
        final SemanticModelRequest request = fixture.model.requests.single;
        final InferenceContextSnapshot frozen = request.context;
        final SourceInstructionGroup group = frozen.instructionGroups
            .whereType<SourceInstructionGroup>()
            .single;
        final InferenceInstructionMaterial material = group.materials.single;
        expect(group.sourceId, sourceId);
        expect(material.text, 'Captured once.');
        expect(material.revision, 'v1');
        expect(material, isNot(same(supplied.single)));
        final List<ExecutionEventRecord> inFlight = fixture.run.journal.records;
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationStarted>(),
          hasLength(1),
        );
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationSettled>(),
          isEmpty,
        );

        supplied.clear();
        await registration.close();
        fixture.registerSource(
          sourceId,
          failureMode: mode,
          snapshot: (InferenceContextSourceContext context) async {
            replacementCaptures++;
            return <InferenceContextMaterial>[
              InferenceInstructionMaterial(
                key: 'frozen',
                text: 'Replacement context.',
                revision: 'v2',
              ),
            ];
          },
        );
        expect(replacementCaptures, 0);
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(fixture.run.journal.records, orderedEquals(inFlight));
        expect(group.materials.single, same(material));
        expect(
          request.instructions,
          '$chatToolNarrationGuidance\n\nCaptured once.',
        );
        expect(
          renderInferenceInstructions(frozen),
          '$chatToolNarrationGuidance\n\nCaptured once.',
        );
        expect(
          frozen.sourceResults.single.status,
          InferenceContextSourceStatus.contributed,
        );
        expect(frozen.sourceResults.single.failure, isNull);
        releaseModel.complete();
        await running;

        expect(fixture.run.state, RunState.completed);
        expect(fixture.run.failure, isNull);
        expect(captures, 1);
        expect(replacementCaptures, 1);
        expect(fixture.model.requests, hasLength(2));
        expect(fixture.model.requests.first.context, same(frozen));
        expect(
          request.instructions,
          '$chatToolNarrationGuidance\n\nCaptured once.',
        );
        final InferenceContextSnapshot next =
            fixture.model.requests.last.context;
        final SourceInstructionGroup replacement = next.instructionGroups
            .whereType<SourceInstructionGroup>()
            .single;
        expect(replacement.sourceId, sourceId);
        expect(replacement.materials.single.key, material.key);
        expect(replacement.materials.single.revision, 'v2');
        expect(next.sourceResults.single.failure, isNull);
        expect(
          next.sourceResults.single.status,
          InferenceContextSourceStatus.contributed,
        );
        expect(
          fixture.model.requests.last.instructions,
          '$chatToolNarrationGuidance\n\nReplacement context.',
        );
        expect(fixture.model.sawCorrelatedContinuation, isTrue);
        expect(fixture.executable.executions, 1);
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationFailed>(),
          isEmpty,
        );
        expect(journalEvents(fixture.run).whereType<RunFailed>(), isEmpty);
        expect(
          journalEvents(fixture.run).whereType<ModelInvocationSettled>(),
          hasLength(2),
        );
        expect(
          journalEvents(
            fixture.run,
          ).whereType<ModelInvocationSettled>().first.settlement,
          ModelSettlement.completed,
        );
        expect(
          fixture.history.snapshot().entries.map(
            (ChatEntry entry) => entry.content,
          ),
          <String>['Inspect.', 'Complete.'],
        );
      },
    );
  }

  test(
    'canonical Session stored strategy selects the contribution without fallback',
    () async {
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ChatStrategyPlugin chat = ChatStrategyPlugin();
      addTearDown(chat.activate(extensions).close);
      final OrchestrationStrategyId selectedId = OrchestrationStrategyId(
        'dev.adele.strategy.selected',
      );
      final List<Session> materialized = <Session>[];
      final List<String> callbacks = <String>[];
      addTearDown(
        extensions
            .register(
              point: orchestrationStrategyContributions,
              id: ExtensionId('dev.adele.test.selected'),
              value: OrchestrationStrategyContribution(
                strategyId: selectedId,
                materialize: (OrchestrationStrategyHostContext context) {
                  materialized.add(context.session);
                  return _CompletingExecution(context.host, callbacks);
                },
              ),
            )
            .close,
      );
      final OrchestrationTestLifecycle topology =
          await OrchestrationTestLifecycle.create(
            extensions,
            SessionId('routing-session'),
          );
      final Session session = topology.createSession(selectedId);
      final HostedChatModel model = HostedChatModel();
      final InspectionExecutable executable = InspectionExecutable();
      final SessionOrchestrationRun execution =
          await createSessionOrchestrationRun(
            maxModelInvocations: 1,
            lifecycle: topology.lifecycle,
            contextComposer: InferenceContextComposer(extensions),
            sessionId: session.id,
            runId: RunId('routing-run'),
            model: model,
            toolCatalog: inspectionToolCatalog(executable),
            policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          );

      expect(materialized.single, same(session));
      expect(topology.lifecycle.store.session(session.id), same(session));
      expect(session.strategyId, selectedId);
      expect(execution.run.sessionId, session.id);
      expect(execution.run.state, RunState.created);
      expect(callbacks, isEmpty);
      await execution.start();

      expect(callbacks, <String>['start']);
      expect(execution.run.state, RunState.completed);
      expect(
        journalEvents(
          execution.run,
        ).map((ExecutionEvent event) => event.runtimeType),
        <Type>[RunStarted, RunCompleted],
      );
      expect(model.invocations, 0);
      expect(executable.executions, 0);
      expect(chat.sessions.obtain(session.id).snapshot().entries, isEmpty);
    },
  );

  test(
    'supplied Run strategy rejects foreign, mismatched, ambiguous and replaced bindings',
    () async {
      final extensions = ExtensionRegistry();
      final strategyId = OrchestrationStrategyId('dev.adele.strategy.pinned');
      final extensionId = ExtensionId('dev.adele.test.pinned');
      final callbacks = <String>[];
      var materializations = 0;
      final contribution = OrchestrationStrategyContribution(
        strategyId: strategyId,
        materialize: (context) {
          materializations++;
          return _CompletingExecution(context.host, callbacks);
        },
      );
      final first = extensions.register(
        point: orchestrationStrategyContributions,
        id: extensionId,
        value: contribution,
      );
      addTearDown(first.close);
      final topology = await OrchestrationTestLifecycle.create(
        extensions,
        SessionId('pinned-session'),
      );
      final session = topology.createSession(strategyId);
      final selected = topology.lifecycle.resolveSessionStrategy(session.id);
      var nextRun = 1;
      Future<SessionOrchestrationRun> create(
        ResolvedOrchestrationStrategy binding, {
        SessionId? id,
      }) => createSessionOrchestrationRun(
        maxModelInvocations: 1,
        lifecycle: topology.lifecycle,
        sessionId: id ?? session.id,
        runId: RunId('pinned-run-${nextRun++}'),
        contextComposer: InferenceContextComposer(extensions),
        model: HostedChatModel(),
        toolCatalog: inspectionToolCatalog(InspectionExecutable()),
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        resolvedStrategy: binding,
      );
      final foreign = ExtensionRegistry();
      foreign.register(
        point: orchestrationStrategyContributions,
        id: extensionId,
        value: contribution,
      );
      await expectLater(
        create(OrchestrationStrategyResolver(foreign).resolve(strategyId)),
        throwsArgumentError,
      );
      await expectLater(
        create(selected, id: SessionId('unknown-session')),
        throwsStateError,
      );
      final otherId = OrchestrationStrategyId('dev.adele.strategy.other');
      final other = extensions.register(
        point: orchestrationStrategyContributions,
        id: ExtensionId('dev.adele.test.other'),
        value: OrchestrationStrategyContribution(
          strategyId: otherId,
          materialize: (_) => throw StateError('Must not materialize.'),
        ),
      );
      addTearDown(other.close);
      await expectLater(
        create(topology.lifecycle.strategyResolver.resolve(otherId)),
        throwsArgumentError,
      );
      final duplicate = extensions.register(
        point: orchestrationStrategyContributions,
        id: ExtensionId('dev.adele.test.duplicate'),
        value: contribution,
      );
      await expectLater(
        create(selected),
        throwsA(isA<AmbiguousOrchestrationStrategy>()),
      );
      await duplicate.close();
      final initialRun = await create(selected);
      await initialRun.start();
      expect(materializations, 1);
      await first.close();
      final second = extensions.register(
        point: orchestrationStrategyContributions,
        id: extensionId,
        value: contribution,
      );
      addTearDown(second.close);
      await expectLater(
        create(selected),
        throwsA(isA<StaleExtensionBinding>()),
      );
      expect(materializations, 1);
      final next = await create(
        topology.lifecycle.resolveSessionStrategy(session.id),
      );
      await next.start();
      expect(materializations, 2);
      expect(topology.lifecycle.store.session(session.id), same(session));
    },
  );

  for (final bool ambiguous in <bool>[false, true]) {
    test(
      'supplied strategy rejects ${ambiguous ? 'ambiguity' : 'replacement'} during materialization',
      () async {
        final extensions = ExtensionRegistry();
        final id = OrchestrationStrategyId('dev.adele.strategy.pending');
        final extensionId = ExtensionId('dev.adele.test.pending');
        final entered = Completer<void>();
        final release = Completer<void>();
        late _CompletingExecution allocated;
        final registration = extensions.register(
          point: orchestrationStrategyContributions,
          id: extensionId,
          value: OrchestrationStrategyContribution(
            strategyId: id,
            materialize: (context) async {
              allocated = _CompletingExecution(context.host, []);
              entered.complete();
              await release.future;
              return allocated;
            },
          ),
        );
        addTearDown(registration.close);
        final topology = await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('pending-session'),
        );
        final session = topology.createSession(id);
        final pending = createSessionOrchestrationRun(
          maxModelInvocations: 1,
          lifecycle: topology.lifecycle,
          sessionId: session.id,
          runId: RunId('pending-run'),
          contextComposer: InferenceContextComposer(extensions),
          model: HostedChatModel(),
          toolCatalog: inspectionToolCatalog(InspectionExecutable()),
          policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          resolvedStrategy: topology.lifecycle.resolveSessionStrategy(
            session.id,
          ),
        );
        final check = expectLater(
          pending,
          throwsA(
            ambiguous
                ? isA<AmbiguousOrchestrationStrategy>()
                : isA<StaleExtensionBinding>(),
          ),
        );
        await entered.future;
        if (!ambiguous) await registration.close();
        var replacementCalls = 0;
        final replacement = extensions.register(
          point: orchestrationStrategyContributions,
          id: ambiguous ? ExtensionId('dev.adele.test.competing') : extensionId,
          value: OrchestrationStrategyContribution(
            strategyId: id,
            materialize: (context) {
              replacementCalls++;
              return _CompletingExecution(context.host, []);
            },
          ),
        );
        addTearDown(replacement.close);
        release.complete();
        await check;
        expect(allocated.closed, isTrue);
        expect(replacementCalls, 0);
      },
    );

    test(
      'canonical Run rejects ${ambiguous ? 'ambiguous' : 'unavailable'} stored strategy without fallback',
      () async {
        final ExtensionRegistry extensions = ExtensionRegistry();
        final ChatStrategyPlugin chat = ChatStrategyPlugin();
        addTearDown(chat.activate(extensions).close);
        final OrchestrationStrategyId selectedId = OrchestrationStrategyId(
          'dev.adele.strategy.selected',
        );
        final List<String> callbacks = <String>[];
        final OrchestrationStrategyContribution contribution =
            OrchestrationStrategyContribution(
              strategyId: selectedId,
              materialize: (OrchestrationStrategyHostContext context) {
                callbacks.add('materialize');
                return _CompletingExecution(context.host, callbacks);
              },
            );
        final ExtensionRegistration selected = extensions.register(
          point: orchestrationStrategyContributions,
          id: ExtensionId('dev.adele.test.selected'),
          value: contribution,
        );
        addTearDown(selected.close);
        final OrchestrationTestLifecycle topology =
            await OrchestrationTestLifecycle.create(
              extensions,
              SessionId('unresolved-session'),
            );
        final Session session = topology.createSession(selectedId);
        final Object authority = topology.lifecycle.store
            .requireSessionAuthority(session.id);
        if (ambiguous) {
          addTearDown(
            extensions
                .register(
                  point: orchestrationStrategyContributions,
                  id: ExtensionId('dev.adele.test.duplicate'),
                  value: contribution,
                )
                .close,
          );
        } else {
          await selected.close();
        }
        final HostedChatModel model = HostedChatModel();
        final InspectionExecutable executable = InspectionExecutable();
        Future<SessionOrchestrationRun> create(SessionId id) =>
            createSessionOrchestrationRun(
              maxModelInvocations: 1,
              lifecycle: topology.lifecycle,
              contextComposer: InferenceContextComposer(extensions),
              sessionId: id,
              runId: RunId('unresolved-run'),
              model: model,
              toolCatalog: inspectionToolCatalog(executable),
              policy: const FixedToolPolicy(ToolPolicyDecision.allow),
            );

        await expectLater(
          () => create(session.id),
          throwsA(
            ambiguous
                ? isA<AmbiguousOrchestrationStrategy>()
                      .having(
                        (AmbiguousOrchestrationStrategy error) =>
                            error.strategyId,
                        'stored strategy',
                        selectedId,
                      )
                      .having(
                        (AmbiguousOrchestrationStrategy error) =>
                            error.extensionIds,
                        'competing registrations',
                        <ExtensionId>[
                          ExtensionId('dev.adele.test.duplicate'),
                          ExtensionId('dev.adele.test.selected'),
                        ],
                      )
                : isA<OrchestrationStrategyUnavailable>().having(
                    (OrchestrationStrategyUnavailable error) =>
                        error.strategyId,
                    'stored strategy',
                    selectedId,
                  ),
          ),
        );
        await expectLater(
          () => create(SessionId('unpublished-session')),
          throwsStateError,
        );
        expect(callbacks, isEmpty);
        expect(model.invocations, 0);
        expect(executable.executions, 0);
        expect(topology.lifecycle.store.session(session.id), same(session));
        expect(session.strategyId, selectedId);
        expect(
          topology.lifecycle.store.requireSessionAuthority(session.id),
          same(authority),
        );
        expect(chat.sessions.obtain(session.id).snapshot().entries, isEmpty);
      },
    );
  }

  test(
    'invalid and duplicate approval resumes preserve pending authority and evidence',
    () async {
      final HostedChatFixture fixture = await createHostedChatFixture(
        ToolPolicyDecision.ask,
      );
      final ToolApprovalResolution early = ToolApprovalResolution(
        interruptionId: RunInterruptionId('not-pending'),
        toolInvocationId: ToolInvocationId('not-pending'),
        approved: true,
      );
      await expectLater(
        fixture.strategy.resolveApproval(early),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.state, RunState.created);
      expect(fixture.run.journal.records, isEmpty);
      expect(fixture.model.invocations, 0);
      await fixture.strategy.start();
      final ToolApprovalResolution valid = approvePendingTool(fixture.run);
      final ToolApprovalInterruption pending =
          fixture.run.interruptions.values.single as ToolApprovalInterruption;
      final List<ExecutionEventRecord> waiting = fixture.run.journal.records;
      for (final ToolApprovalResolution invalid in <ToolApprovalResolution>[
        ToolApprovalResolution(
          interruptionId: early.interruptionId,
          toolInvocationId: valid.toolInvocationId,
          approved: true,
        ),
        ToolApprovalResolution(
          interruptionId: valid.interruptionId,
          toolInvocationId: early.toolInvocationId,
          approved: true,
        ),
      ]) {
        await expectLater(
          fixture.strategy.resolveApproval(invalid),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(fixture.run.state, RunState.waiting);
        expect(fixture.run.interruptions.values.single, same(pending));
        expect(fixture.run.journal.records, orderedEquals(waiting));
        expect(fixture.run.failure, isNull);
        expect(fixture.executable.executions, 0);
        expect(fixture.model.invocations, 1);
      }
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.journal.records, orderedEquals(waiting));
      await fixture.strategy.resolveApproval(valid);
      expect(fixture.run.state, RunState.completed);
      expect(fixture.run.interruptions, isEmpty);
      expect(fixture.executable.executions, 1);
      expect(fixture.model.invocations, 2);
      expect(fixture.model.sawCorrelatedContinuation, isTrue);
      expect(
        journalEvents(fixture.run).whereType<RunInterruptionResolved>(),
        hasLength(1),
      );
      final List<ExecutionEventRecord> completed = fixture.run.journal.records;
      await expectLater(
        fixture.strategy.resolveApproval(valid),
        throwsA(isA<InvalidRunOperation>()),
      );
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.journal.records, orderedEquals(completed));
      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.executions, 1);
      expect(fixture.model.invocations, 2);
    },
  );

  test(
    'invalid caller resumes preserve the unprocessed approval batch',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(
            decisions: <int, ToolPolicyDecision>{2: ToolPolicyDecision.ask},
          );
      await fixture.strategy.start();
      final ToolApprovalResolution valid = approvePendingTool(fixture.run);
      final RunInterruption pending = fixture.run.interruptions.values.single;
      final List<ExecutionEventRecord> waiting = fixture.run.journal.records;
      for (final ToolApprovalResolution invalid in <ToolApprovalResolution>[
        ToolApprovalResolution(
          interruptionId: RunInterruptionId('wrong-interruption'),
          toolInvocationId: valid.toolInvocationId,
          approved: true,
        ),
        ToolApprovalResolution(
          interruptionId: valid.interruptionId,
          toolInvocationId: ToolInvocationId('wrong-tool'),
          approved: true,
        ),
      ]) {
        await expectLater(
          fixture.strategy.resolveApproval(invalid),
          throwsA(isA<InvalidRunOperation>()),
        );
      }
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.run.failure, isNull);
      expect(fixture.run.interruptions.values.single, same(pending));
      expect(fixture.run.journal.records, orderedEquals(waiting));
      expect(fixture.executable.completed, <int>[1]);
      expect(fixture.model.requests, hasLength(1));

      await fixture.strategy.resolveApproval(valid);

      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.completed, <int>[1, 2, 3]);
      expect(fixture.model.requests, hasLength(2));
      expect(
        fixture.outcomes.map(
          (SemanticToolOutcomeInput input) => input.providerCallId,
        ),
        <String>['call-1', 'call-2', 'call-3'],
      );
      expect(fixture.events.whereType<RunInterruptionResolved>(), hasLength(1));
      expect(fixture.events.whereType<RunFailed>(), isEmpty);
    },
  );

  test(
    'reentrant start and approval cannot advance an in-flight resume',
    () async {
      final HostedChatBatchFixture fixture =
          await HostedChatBatchFixture.create(
            decisions: <int, ToolPolicyDecision>{2: ToolPolicyDecision.ask},
          );
      await fixture.strategy.start();
      final ToolApprovalResolution resolution = approvePendingTool(fixture.run);
      final Completer<void> started = Completer<void>();
      final Completer<void> release = Completer<void>();
      fixture.executable.beforeTerminal = (int step) async {
        if (step == 2) {
          started.complete();
          await release.future;
        }
      };
      final Future<void> resuming = fixture.strategy.resolveApproval(
        resolution,
      );
      await started.future;
      final List<ExecutionEventRecord> inFlight = fixture.run.journal.records;
      await expectLater(
        fixture.strategy.resolveApproval(resolution),
        throwsA(isA<InvalidRunOperation>()),
      );
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.state, RunState.running);
      expect(fixture.run.failure, isNull);
      expect(fixture.run.journal.records, orderedEquals(inFlight));
      expect(fixture.executable.timeline, <String>[
        'start-1',
        'complete-1',
        'start-2',
      ]);
      expect(fixture.model.requests, hasLength(1));
      expect(fixture.events.whereType<RunInterruptionResolved>(), hasLength(1));
      release.complete();
      await resuming;

      expect(fixture.run.state, RunState.completed);
      expect(fixture.executable.timeline, <String>[
        'start-1',
        'complete-1',
        'start-2',
        'complete-2',
        'start-3',
        'complete-3',
      ]);
      expect(fixture.model.requests, hasLength(2));
      expect(
        fixture.outcomes.map(
          (SemanticToolOutcomeInput input) => input.providerCallId,
        ),
        <String>['call-1', 'call-2', 'call-3'],
      );
      expect(fixture.events.whereType<RunInterruptionResolved>(), hasLength(1));
      expect(fixture.events.whereType<ToolExecutionStarted>(), hasLength(3));
      expect(fixture.events.whereType<RunFailed>(), isEmpty);
    },
  );
}

void _expectContextPreparationFailed(HostedChatFixture fixture) {
  expect(fixture.run.state, RunState.failed);
  expect(fixture.run.failure, isA<InferenceContextSourceFailed>());
  expect(fixture.model.requests, isEmpty);
  expect(fixture.model.invocations, 0);
  expect(fixture.executable.executions, 0);
  expect(fixture.strategy.lastModelTools, isNull);
  expect(fixture.strategy.lastToolInvocation, isNull);
  expect(fixture.strategy.lastToolOutcome, isNull);
  final Iterable<ExecutionEvent> events = journalEvents(fixture.run);
  expect(events.whereType<ModelInvocationStarted>(), isEmpty);
  expect(events.whereType<ModelInvocationFailed>(), isEmpty);
  expect(events.map((ExecutionEvent event) => event.runtimeType), <Type>[
    RunStarted,
    RunFailed,
  ]);
  expect(events.whereType<RunFailed>().single.error, same(fixture.run.failure));
  expect(
    fixture.history.snapshot().entries.map((ChatEntry entry) => entry.content),
    <String>['Inspect.'],
  );
}

final class _ForgedToolSnapshot implements StrategyToolSnapshot {}

final class _ScriptedExecution implements OrchestrationExecution {
  _ScriptedExecution(this.host);

  final OrchestrationExecutionHost host;
  late Future<void> Function() onStart;
  Future<void> Function(ToolApprovalResolution)? onResume;
  Future<void> Function()? onClose;

  @override
  Future<void> start() => onStart();

  @override
  Future<void> resolveApproval(ToolApprovalResolution resolution) =>
      onResume!(resolution);

  @override
  Future<void> close() async => onClose?.call();
}

final class _CompletingExecution implements OrchestrationExecution {
  _CompletingExecution(this.host, this.callbacks);

  final OrchestrationExecutionHost host;
  final List<String> callbacks;
  bool closed = false;

  @override
  Future<void> close() async => closed = true;

  @override
  Future<void> start() async {
    callbacks.add('start');
    host.start();
    host.complete();
  }

  @override
  Future<void> resolveApproval(ToolApprovalResolution resolution) =>
      throw const InvalidRunOperation(
        'This fixture does not request approval.',
      );
}
