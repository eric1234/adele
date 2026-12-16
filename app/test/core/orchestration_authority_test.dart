import 'dart:async';

import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/orchestration_test_lifecycle.dart';

void main() {
  test('async native materialization keeps host authority disabled', () async {
    final Completer<void> entered = Completer<void>();
    final Completer<void> release = Completer<void>();
    late OrchestrationExecutionHost host;
    bool published = false;
    final Future<_Fixture> creating =
        _Fixture.create(
          duringMaterialize: (value) async {
            host = value;
            entered.complete();
            await release.future;
            expect(host.start, throwsA(isA<InvalidRunOperation>()));
          },
        ).then((value) {
          published = true;
          return value;
        });
    await entered.future;
    expect(published, isFalse);
    expect(host.state, RunState.created);
    expect(host.start, throwsA(isA<InvalidRunOperation>()));
    release.complete();
    final _Fixture fixture = await creating;
    expect(fixture.run.journal.records, isEmpty);
    await fixture.strategy.close();
    expect(fixture.execution.closeCalls, 1);
  });

  for (final bool waiting in [false, true]) {
    test(
      'close releases ${waiting ? 'waiting' : 'unstarted'} execution exactly '
      'once without changing evidence or approvals',
      () async {
        final _Fixture fixture = await _Fixture.create();
        if (waiting) await fixture.strategy.start();
        final RunState state = fixture.run.state;
        final records = fixture.run.journal.records;
        final interruptions = Map.of(fixture.run.interruptions);
        final resolution = waiting
            ? _decision(fixture.run, true)
            : ToolApprovalResolution(
                interruptionId: RunInterruptionId('unused'),
                toolInvocationId: ToolInvocationId('unused'),
                approved: true,
              );
        final Completer<void> release = Completer<void>();
        fixture.execution.onClose = () => release.future;
        await fixture.registration.close();
        final Future<void> closing = fixture.strategy.close();
        expect(fixture.strategy.close(), same(closing));
        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );
        await expectLater(
          fixture.strategy.resolveApproval(resolution),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(fixture.execution.closeCalls, 1);
        expect(
          () => fixture.execution.host.fail(StateError('cleanup mutation')),
          throwsA(isA<InvalidRunOperation>()),
        );
        release.complete();
        await closing;
        expect(fixture.strategy.close(), same(closing));
        expect(fixture.run.state, state);
        expect(fixture.run.journal.records, orderedEquals(records));
        expect(fixture.run.interruptions, interruptions);
        expect(fixture.store.runRecord(fixture.run.id), isNull);
        expect(fixture.execution.approvalCalls, 0);
        expect(fixture.tool.executions, 0);
      },
    );
  }

  for (final bool resume in [false, true]) {
    test(
      'close drains active ${resume ? 'approval' : 'start'} before forwarding '
      'cleanup, retaining settlement evidence',
      () async {
        final _Fixture fixture = await _Fixture.create();
        if (resume) await fixture.strategy.start();
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        Future<void> suspend() async {
          entered.complete();
          await release.future;
        }

        if (resume) {
          fixture.tool.beforeTerminal = suspend;
        } else {
          fixture.model.beforeSettlement = suspend;
        }
        final Future<void> advancing = resume
            ? fixture.strategy.resolveApproval(_decision(fixture.run, true))
            : fixture.strategy.start();
        await entered.future;
        final records = fixture.run.journal.records;
        bool closed = false;
        final Future<void> closing = fixture.strategy.close();
        final Future<void> observed = closing.then((_) => closed = true);
        expect(fixture.strategy.close(), same(closing));
        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(closed, isFalse);
        expect(fixture.execution.closeCalls, 0);
        expect(fixture.run.journal.records, orderedEquals(records));
        release.complete();
        await advancing;
        await observed;
        expect(fixture.execution.closeCalls, 1);
        expect(
          fixture.run.state,
          resume ? RunState.completed : RunState.waiting,
        );
        expect(
          fixture.events.whereType<ModelInvocationSettled>(),
          hasLength(1),
        );
        expect(
          fixture.events.whereType<ToolExecutionCompleted>(),
          hasLength(resume ? 1 : 0),
        );
        expect(fixture.events.whereType<RunFailed>(), isEmpty);
        expect(fixture.run.interruptions, resume ? isEmpty : hasLength(1));
      },
    );
  }

  for (final bool fails in [false, true]) {
    test('terminal ${fails ? 'failure' : 'success'} releases automatically and '
        'retains cleanup failure only on close', () async {
      final _Fixture fixture = await _Fixture.create();
      final StateError primary = StateError('advancement failed');
      final StateError cleanup = StateError('cleanup failed');
      fixture.execution.onClose = () async => throw cleanup;
      await fixture.strategy.start();
      expect(fixture.execution.closeCalls, 0);
      if (fails) {
        fixture.execution.completeOnApproval = false;
        fixture.execution.beforeReturn = () async => throw primary;
      }
      final Future<void> advancing = fixture.strategy.resolveApproval(
        _decision(fixture.run, true),
      );
      if (fails) {
        await expectLater(advancing, throwsA(same(primary)));
      } else {
        await advancing;
      }
      expect(fixture.execution.closeCalls, 1);
      expect(fixture.run.state, fails ? RunState.failed : RunState.completed);
      expect(fixture.run.failure, fails ? same(primary) : isNull);
      final record = fixture.store.runRecord(fixture.run.id)!;
      expect(record.sessionId, fixture.run.sessionId);
      expect(
        record.state,
        fails ? RunTerminalState.failed : RunTerminalState.completed,
      );
      final records = fixture.run.journal.records;
      final Future<void> closing = fixture.strategy.close();
      expect(fixture.strategy.close(), same(closing));
      await expectLater(closing, throwsA(same(cleanup)));
      await expectLater(fixture.strategy.close(), throwsA(same(cleanup)));
      expect(fixture.execution.closeCalls, 1);
      expect(fixture.run.journal.records, orderedEquals(records));
      expect(fixture.store.runsForSession(fixture.run.sessionId), [record]);
    });
  }

  for (final duringModel in [true, false]) {
    test(
      'application exit interrupts ${duringModel ? 'model' : 'tool'} collection without awaiting cancellation or inventing terminal evidence',
      () async {
        final fixture = await _Fixture.create(
          decision: ToolPolicyDecision.allow,
        );
        final entered = Completer<void>();
        final cancellation = Completer<void>();
        var cancellations = 0;
        Future<void> cancel() {
          cancellations++;
          return cancellation.future;
        }

        final modelEvents = StreamController<ModelEvent>(
          onListen: entered.complete,
          onCancel: cancel,
        );
        final toolEvents = StreamController<ToolExecutionEvent>(
          onListen: entered.complete,
          onCancel: cancel,
        );
        if (duringModel) {
          fixture.model.events = (_) => modelEvents.stream;
        } else {
          fixture.tool.events = toolEvents.stream;
        }
        final advancing = fixture.strategy.start();
        final interrupted = expectLater(advancing, throwsA(isA<Exception>()));
        await entered.future;
        final records = fixture.run.journal.records;
        final closing = fixture.strategy.close();
        fixture.strategy.interruptForApplicationExit();
        expect(cancellations, 1);
        fixture.strategy.interruptForApplicationExit();
        await interrupted.timeout(const Duration(seconds: 1));
        await closing.timeout(const Duration(seconds: 1));
        expect(cancellation.isCompleted, isFalse);
        expect(fixture.strategy.close(), same(closing));
        expect(fixture.execution.closeCalls, 1);
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(fixture.run.journal.records, records);
        expect(fixture.store.runRecord(fixture.run.id), isNull);
        expect(fixture.execution.host.complete, throwsA(isA<Exception>()));
        expect(
          () => fixture.execution.host.fail(StateError('late failure')),
          throwsA(isA<Exception>()),
        );
        if (duringModel) {
          modelEvents.add(
            ModelInvocationSettledEvent(
              invocationId: ModelInvocationId('run-authority-model-1'),
            ),
          );
        } else {
          toolEvents.add(
            ToolExecutionTerminal(
              ToolOutcome(
                disposition: ToolOutcomeDisposition.success,
                effectCertainty: EffectCertainty.knownOccurred,
                modelContent: 'Late result',
              ),
            ),
          );
        }
        cancellation.completeError(StateError('late cleanup failure'));
        await Future<void>.delayed(Duration.zero);
        expect(fixture.run.journal.records, records);
        expect(cancellations, 1);
        unawaited(modelEvents.close());
        unawaited(toolEvents.close());
      },
    );
  }

  for (final fails in [false, true]) {
    test(
      'application exit fences late tool preflight ${fails ? 'failure' : 'approval'}',
      () async {
        final fixture = await _Fixture.create();
        final entered = Completer<void>();
        final release = Completer<void>();
        fixture.tool.beforeDescription = () async {
          entered.complete();
          await release.future;
          if (fails) throw StateError('late description failure');
        };
        final advancing = fixture.strategy.start();
        final interrupted = expectLater(advancing, throwsA(isA<Exception>()));
        await entered.future;
        final records = fixture.run.journal.records;
        fixture.strategy.interruptForApplicationExit();
        release.complete();
        await interrupted;
        await fixture.strategy.close();
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.interruptions, isEmpty);
        expect(fixture.run.journal.records, records);
        expect(fixture.strategy.lastToolOutcome, isNull);
        expect(fixture.tool.executions, 0);
        expect(fixture.store.runRecord(fixture.run.id), isNull);
      },
    );
  }

  test(
    'application exit drops deferred failure after detached mechanics',
    () async {
      final fixture = await _Fixture.create(decision: ToolPolicyDecision.allow);
      final entered = Completer<void>();
      var cancellations = 0;
      final events = StreamController<ModelEvent>(
        onListen: entered.complete,
        onCancel: () => cancellations++,
      );
      late Future<void> interrupted;
      fixture.execution.beforeReturn = () async {
        fixture.model.events = (_) => events.stream;
        interrupted = expectLater(
          fixture.execution.host.invokeModel(
            StrategyInferenceMaterial(input: const []),
          ),
          throwsA(isA<Exception>()),
        );
        await entered.future;
        fixture.execution.host.complete();
      };
      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(fixture.run.state, RunState.running);
      final records = fixture.run.journal.records;
      fixture.strategy.interruptForApplicationExit();
      await interrupted;
      await fixture.strategy.close();
      expect(cancellations, 1);
      expect(fixture.run.state, RunState.running);
      expect(fixture.run.failure, isNull);
      expect(fixture.run.journal.records, records);
      expect(fixture.store.runRecord(fixture.run.id), isNull);
      expect(fixture.execution.closeCalls, 1);
      await events.close();
    },
  );

  test(
    'close retains an already cancelled Run without cancelling waiting work',
    () async {
      final fixture = await _Fixture.create();
      await fixture.strategy.start();
      expect(fixture.store.runRecord(fixture.run.id), isNull);
      fixture.run.cancel();
      await fixture.strategy.close();
      await fixture.strategy.close();
      expect(fixture.run.state, RunState.cancelled);
      expect(
        fixture.store.runsForSession(fixture.run.sessionId).single.state,
        RunTerminalState.cancelled,
      );
      expect(fixture.tool.executions, 0);
    },
  );

  for (final bool foreign in <bool>[true, false]) {
    test(
      'escaped ${foreign ? 'foreign' : 'used'} snapshot error fails the active Run with evidence',
      () async {
        final _Fixture? donor = foreign ? await _Fixture.create() : null;
        await donor?.strategy.start();
        final List<ExecutionEventRecord>? donorRecords =
            donor?.run.journal.records;
        final _Fixture fixture = await _Fixture.create(
          decision: ToolPolicyDecision.allow,
        );
        fixture.execution.beforeProposal = () async {
          final StrategyModelTurn turn =
              donor?.execution.turn ?? fixture.execution.turn;
          await fixture.execution.host.processProposal(
            tools: turn.tools,
            proposal: (turn.output.single as ModelToolProposalOutput).proposal,
          );
        };

        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );

        expect(fixture.run.state, RunState.failed);
        expect(fixture.run.failure, isA<InvalidRunOperation>());
        expect(fixture.run.interruptions, isEmpty);
        expect(fixture.events.last, isA<RunFailed>());
        expect(
          fixture.events.whereType<RunFailed>().single.error,
          same(fixture.run.failure),
        );
        expect(fixture.model.requests, hasLength(1));
        expect(fixture.events.whereType<ModelOutputObserved>(), hasLength(1));
        expect(
          fixture.events.whereType<ModelInvocationSettled>(),
          hasLength(1),
        );
        expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(fixture.tool.executions, foreign ? 0 : 1);
        expect(
          fixture.events.whereType<ToolInvocationPrepared>(),
          hasLength(foreign ? 0 : 1),
        );
        expect(
          fixture.events.whereType<ToolExecutionCompleted>(),
          hasLength(foreign ? 0 : 1),
        );
        if (donor != null) {
          expect(donor.run.state, RunState.waiting);
          expect(donor.run.journal.records, orderedEquals(donorRecords!));
          expect(donor.tool.executions, 0);
          await donor.strategy.resolveApproval(_decision(donor.run, true));
          expect(donor.run.state, RunState.completed);
          expect(donor.tool.executions, 1);
        }
      },
    );
  }

  for (final bool duringApproval in <bool>[false, true]) {
    test(
      'strategy-owned invalid operation fails ${duringApproval ? 'resumed' : 'waiting'} Run',
      () async {
        final _Fixture fixture = await _Fixture.create();
        if (duringApproval) {
          await fixture.strategy.start();
          fixture.execution.completeOnApproval = false;
        }
        const InvalidRunOperation error = InvalidRunOperation('Strategy bug');
        late List<ExecutionEventRecord> beforeFailure;
        fixture.execution.beforeReturn = () async {
          beforeFailure = fixture.run.journal.records;
          throw error;
        };

        await expectLater(
          duringApproval
              ? fixture.strategy.resolveApproval(_decision(fixture.run, true))
              : fixture.strategy.start(),
          throwsA(same(error)),
        );

        expect(fixture.run.state, RunState.failed);
        expect(fixture.run.failure, same(error));
        expect(fixture.run.interruptions, isEmpty);
        expect(
          fixture.run.journal.records.take(beforeFailure.length),
          orderedEquals(beforeFailure),
        );
        expect(
          fixture.run.journal.records,
          hasLength(beforeFailure.length + 1),
        );
        expect(fixture.events.whereType<RunFailed>().single.error, same(error));
        expect(fixture.model.requests, hasLength(1));
        expect(fixture.tool.executions, duringApproval ? 1 : 0);
      },
    );
  }

  for (final bool factoryThrows in <bool>[false, true]) {
    test(
      '${factoryThrows ? 'throwing' : 'successful'} materializer cannot operate its host before wrapper start',
      () async {
        final _Model model = _Model();
        final _Tool tool = _Tool();
        final StateError failure = StateError('Factory failed');
        final List<Future<void>> rejected = <Future<void>>[];
        late OrchestrationExecutionHost retainedHost;
        late Future<void> deferredProbe;
        final Matcher blocked = throwsA(
          isA<InvalidRunOperation>().having(
            (InvalidRunOperation error) => error.message,
            'activation guard',
            contains('outside active strategy advancement'),
          ),
        );
        void probe(OrchestrationExecutionHost host) {
          expect(host.id, RunId('run-authority'));
          expect(host.sessionId, SessionId('session-authority'));
          expect(host.state, RunState.created);
          host.validateBinding();
          expect(host.start, blocked);
          expect(host.complete, blocked);
          expect(() => host.fail(failure), blocked);
          // These Futures are deliberately not awaited by the materializer.
          rejected.add(
            expectLater(
              host.invokeModel(
                StrategyInferenceMaterial(
                  input: const <SemanticModelInputItem>[],
                ),
              ),
              blocked,
            ),
          );
          rejected.add(
            expectLater(
              host.processProposal(
                tools: _ForgedToolSnapshot(),
                proposal: ProviderToolProposal(
                  providerCallId: 'factory-call',
                  alias: 'test_tool',
                  arguments: const <String, Object?>{},
                ),
              ),
              blocked,
            ),
          );
          rejected.add(
            expectLater(
              host.resolveApproval(
                ToolApprovalResolution(
                  interruptionId: RunInterruptionId('factory-interruption'),
                  toolInvocationId: ToolInvocationId('factory-tool'),
                  approved: true,
                ),
              ),
              blocked,
            ),
          );
        }

        final Future<_Fixture> creating = _Fixture.create(
          model: model,
          tool: tool,
          duringMaterialize: (OrchestrationExecutionHost host) {
            retainedHost = host;
            probe(host);
            deferredProbe = Future<void>.microtask(() => probe(host));
            if (factoryThrows) throw failure;
          },
        );
        final _Fixture? fixture;
        if (factoryThrows) {
          await expectLater(creating, throwsA(same(failure)));
          fixture = null;
        } else {
          fixture = await creating;
        }
        await deferredProbe;
        probe(retainedHost);
        await Future.wait(rejected);

        expect(retainedHost.state, RunState.created);
        expect(model.requests, isEmpty);
        expect(tool.executions, 0);
        if (fixture != null) {
          expect(fixture.run.journal.records, isEmpty);
          await fixture.strategy.start();
          expect(fixture.run.state, RunState.waiting);
          await fixture.strategy.resolveApproval(_decision(fixture.run, true));
          expect(fixture.run.state, RunState.completed);
          expect(model.requests, hasLength(1));
          expect(tool.executions, 1);
          expect(fixture.events.whereType<RunStarted>(), hasLength(1));
          expect(fixture.events.whereType<RunFailed>(), isEmpty);
        }
      },
    );
  }

  test('invalid caller entrypoints never enter strategy callbacks', () async {
    final _Fixture fixture = await _Fixture.create();
    final ToolApprovalResolution early = ToolApprovalResolution(
      interruptionId: RunInterruptionId('not-pending'),
      toolInvocationId: ToolInvocationId('not-pending'),
      approved: true,
    );
    await expectLater(
      fixture.strategy.resolveApproval(early),
      throwsA(isA<InvalidRunOperation>()),
    );
    expect(fixture.execution.approvalCalls, 0);
    expect(fixture.run.journal.records, isEmpty);
    await fixture.strategy.start();
    final ToolApprovalResolution valid = _decision(fixture.run, true);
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
    }
    await expectLater(
      fixture.strategy.start(),
      throwsA(isA<InvalidRunOperation>()),
    );
    expect(fixture.execution.startCalls, 1);
    expect(fixture.execution.approvalCalls, 0);
    expect(fixture.run.state, RunState.waiting);
    expect(fixture.run.journal.records, orderedEquals(waiting));
    await fixture.strategy.resolveApproval(valid);
    expect(fixture.execution.approvalCalls, 1);
    expect(fixture.run.state, RunState.completed);
    expect(fixture.tool.executions, 1);
  });

  test(
    'retirement before start preserves the binding error without execution',
    () async {
      final _Fixture fixture = await _Fixture.create();
      await fixture.registration.close();

      await expectLater(
        fixture.strategy.start(),
        throwsA(isA<StaleExtensionBinding>()),
      );

      expect(fixture.execution.startCalls, 0);
      expect(fixture.execution.closeCalls, 1);
      expect(fixture.run.state, RunState.created);
      expect(fixture.run.failure, isNull);
      expect(fixture.run.journal.records, isEmpty);
      expect(fixture.model.requests, isEmpty);
      expect(fixture.tool.executions, 0);
    },
  );

  for (final InferenceContextFailureMode mode
      in InferenceContextFailureMode.values) {
    test(
      'strategy retirement during $mode context capture fails before model invocation',
      () async {
        final _Fixture fixture = await _Fixture.create();
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        int captures = 0;
        bool captured = false;
        final ExtensionId sourceId = ExtensionId('dev.adele.test.context');
        addTearDown(
          fixture.extensions
              .register(
                point: inferenceContextSources,
                id: sourceId,
                value: InferenceContextSourceContribution(
                  failureMode: mode,
                  snapshot: (InferenceContextSourceContext context) async {
                    captures++;
                    expect(context.session.id, fixture.run.sessionId);
                    expect(context.runId, fixture.run.id);
                    entered.complete();
                    await release.future;
                    captured = true;
                    return <InferenceContextMaterial>[
                      InferenceInstructionMaterial(
                        key: 'valid',
                        text: 'Source remains available.',
                      ),
                    ];
                  },
                ),
              )
              .close,
        );
        final Future<void> failed = expectLater(
          fixture.strategy.start(),
          throwsA(
            isA<StaleExtensionBinding>().having(
              (StaleExtensionBinding error) => error.id,
              'strategy, not source, retired',
              _extensionId,
            ),
          ),
        );
        await entered.future;
        expect(fixture.execution.startCalls, 1);
        expect(fixture.run.state, RunState.running);
        expect(fixture.model.requests, isEmpty);
        final List<ExecutionEventRecord> preparing =
            fixture.run.journal.records;
        expect(fixture.events.single, isA<RunStarted>());

        await fixture.registration.close();
        fixture.extensions.discover(inferenceContextSources).single.validate();
        expect(fixture.run.journal.records, orderedEquals(preparing));
        expect(fixture.run.failure, isNull);
        release.complete();
        await failed;

        expect(captures, 1);
        expect(captured, isTrue);
        expect(fixture.run.state, RunState.failed);
        expect(fixture.run.failure, isA<StaleExtensionBinding>());
        expect(fixture.run.failure, isNot(isA<InferenceContextSourceFailed>()));
        expect(fixture.model.requests, isEmpty);
        expect(fixture.strategy.lastModelTools, isNull);
        expect(fixture.tool.executions, 0);
        expect(fixture.events.whereType<ModelInvocationStarted>(), isEmpty);
        expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(fixture.events.whereType<ModelInvocationSettled>(), isEmpty);
        expect(
          fixture.events.map((ExecutionEvent event) => event.runtimeType),
          <Type>[RunStarted, RunFailed],
        );
        expect(
          fixture.events.whereType<RunFailed>().single.error,
          same(fixture.run.failure),
        );
      },
    );
  }

  for (final bool? approved in <bool?>[null, false, true]) {
    test(
      'escaped ${approved == null ? 'manufactured' : 'substituted ($approved)'} approval fails the strategy Run',
      () async {
        final _Fixture fixture = await _Fixture.create();
        late ToolApprovalResolution rejection;
        late List<ExecutionEventRecord> waiting;
        if (approved == null) {
          fixture.execution.beforeReturn = () async {
            rejection = _decision(fixture.run, false);
            waiting = fixture.run.journal.records;
            await fixture.execution.host.resolveApproval(
              _decision(fixture.run, true),
            );
          };
        } else {
          await fixture.strategy.start();
          rejection = _decision(fixture.run, false);
          waiting = fixture.run.journal.records;
          fixture.execution.substituteResolution =
              (ToolApprovalResolution resolution) => ToolApprovalResolution(
                interruptionId: resolution.interruptionId,
                toolInvocationId: resolution.toolInvocationId,
                approved: approved,
              );
        }

        await expectLater(
          approved == null
              ? fixture.strategy.start()
              : fixture.strategy.resolveApproval(rejection),
          throwsA(isA<InvalidRunOperation>()),
        );

        expect(fixture.run.state, RunState.failed);
        expect(fixture.run.failure, isA<InvalidRunOperation>());
        expect(fixture.run.interruptions, isEmpty);
        expect(
          fixture.run.journal.records.take(waiting.length),
          orderedEquals(waiting),
        );
        expect(fixture.run.journal.records, hasLength(waiting.length + 1));
        expect(
          fixture.events.whereType<RunFailed>().single.error,
          same(fixture.run.failure),
        );
        expect(fixture.events.whereType<RunInterruptionResolved>(), isEmpty);
        expect(fixture.events.whereType<ToolExecutionStarted>(), isEmpty);
        expect(fixture.strategy.lastToolOutcome, isNull);
        expect(fixture.tool.executions, 0);
        expect(fixture.model.requests, hasLength(1));

        final List<ExecutionEventRecord> failed = fixture.run.journal.records;
        await expectLater(
          fixture.execution.host.resolveApproval(rejection),
          throwsA(isA<InvalidRunOperation>()),
        );
        await expectLater(
          fixture.strategy.resolveApproval(rejection),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(fixture.run.journal.records, orderedEquals(failed));
      },
    );
  }

  test(
    'dynamic strategy access cannot expose kernel or snapshot internals',
    () async {
      final _Fixture fixture = await _Fixture.create();
      await fixture.strategy.start();
      final List<ExecutionEventRecord> waiting = fixture.run.journal.records;
      // A private class name alone does not hide public members from dynamic.
      final dynamic publicHost = fixture.execution.host;
      final dynamic publicSnapshot = fixture.execution.turn.tools;
      for (final MapEntry<String, Object? Function()> probe
          in <String, Object? Function()>{
            'host.run': () => publicHost.run,
            'host.lastModelTools': () => publicHost.lastModelTools,
            'host.lastToolInvocation': () => publicHost.lastToolInvocation,
            'host.lastToolOutcome': () => publicHost.lastToolOutcome,
            'snapshot.owner': () => publicSnapshot.owner,
            'snapshot.tools': () => publicSnapshot.tools,
            'snapshot.proposals': () => publicSnapshot.proposals,
          }.entries) {
        expect(
          probe.value,
          throwsA(isA<NoSuchMethodError>()),
          reason: probe.key,
        );
      }
      expect(fixture.run.state, RunState.waiting);
      expect(fixture.run.journal.records, orderedEquals(waiting));
      expect(fixture.tool.executions, 0);
      expect(
        fixture.strategy.lastModelTools,
        same(fixture.model.requests.single.tools),
      );
      expect(
        fixture.strategy.lastToolInvocation,
        same(
          fixture.events.whereType<ToolInvocationPrepared>().single.invocation,
        ),
      );
      expect(fixture.strategy.lastToolOutcome, isNull);
      await fixture.strategy.resolveApproval(_decision(fixture.run, false));
      expect(fixture.run.state, RunState.completed);
      expect(
        fixture.strategy.lastToolOutcome!.disposition,
        ToolOutcomeDisposition.userRejected,
      );
      expect(fixture.tool.executions, 0);
    },
  );

  for (final bool duringModel in <bool>[true, false]) {
    test(
      'escaped misuse defers Run failure until active ${duringModel ? 'model' : 'tool'} terminal evidence',
      () async {
        final _Fixture fixture = await _Fixture.create(
          decision: ToolPolicyDecision.allow,
        );
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        final Completer<void> cleanupEntered = Completer<void>();
        final StateError cleanupFailure = StateError('Detached cleanup failed');
        late List<ExecutionEventRecord> cleanupEvidence;
        fixture.execution.onClose = () async {
          cleanupEvidence = fixture.run.journal.records;
          cleanupEntered.complete();
          throw cleanupFailure;
        };
        Future<void> suspend() async {
          entered.complete();
          await release.future;
        }

        late Future<Object> mechanics;
        late Object misuse;
        fixture.execution.beforeProposal = () async {
          if (duringModel) {
            fixture.model.beforeSettlement = suspend;
            mechanics = fixture.execution.host.invokeModel(
              StrategyInferenceMaterial(
                input: const <SemanticModelInputItem>[],
              ),
            );
          } else {
            fixture.tool.beforeTerminal = suspend;
            mechanics = fixture.execution.host.processProposal(
              tools: fixture.execution.turn.tools,
              proposal:
                  (fixture.execution.turn.output.single
                          as ModelToolProposalOutput)
                      .proposal,
            );
          }
          await entered.future;
          try {
            fixture.execution.host.complete();
          } on Object catch (error) {
            misuse = error;
            rethrow;
          }
        };

        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );
        final List<ExecutionEventRecord> inFlight = fixture.run.journal.records;
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(
          fixture.events.whereType<ModelInvocationSettled>(),
          hasLength(1),
        );
        expect(fixture.events.whereType<ToolExecutionCompleted>(), isEmpty);
        expect(fixture.events.whereType<RunFailed>(), isEmpty);
        expect(fixture.execution.closeCalls, 0);
        expect(fixture.store.runRecord(fixture.run.id), isNull);
        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(fixture.run.journal.records, orderedEquals(inFlight));
        release.complete();
        await mechanics;
        await cleanupEntered.future.timeout(const Duration(seconds: 1));

        expect(fixture.run.state, RunState.failed);
        expect(fixture.run.failure, same(misuse));
        expect(
          fixture.store.runsForSession(fixture.run.sessionId).single.state,
          RunTerminalState.failed,
        );
        expect(fixture.model.requests, hasLength(duringModel ? 2 : 1));
        expect(fixture.tool.executions, duringModel ? 0 : 1);
        expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(
          fixture.run.journal.records.take(inFlight.length),
          orderedEquals(inFlight),
        );
        expect(
          fixture.events
              .skip(inFlight.length)
              .map((ExecutionEvent event) => event.runtimeType),
          <Type>[
            duringModel ? ModelInvocationSettled : ToolExecutionCompleted,
            RunFailed,
          ],
        );
        expect(
          fixture.events.whereType<RunFailed>().single.error,
          same(misuse),
        );
        if (!duringModel) {
          expect(
            fixture.strategy.lastToolOutcome!.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(
            fixture.strategy.lastToolOutcome!.effectCertainty,
            EffectCertainty.knownOccurred,
          );
        }
        expect(cleanupEvidence, orderedEquals(fixture.run.journal.records));
        expect(fixture.execution.closeCalls, 1);
        final Future<void> closing = fixture.strategy.close();
        expect(fixture.strategy.close(), same(closing));
        await expectLater(closing, throwsA(same(cleanupFailure)));
        await expectLater(
          fixture.strategy.close(),
          throwsA(same(cleanupFailure)),
        );
        expect(fixture.execution.closeCalls, 1);
        expect(fixture.run.failure, same(misuse));
        expect(fixture.run.journal.records, orderedEquals(cleanupEvidence));
      },
    );

    test(
      'close drains detached ${duringModel ? 'model' : 'tool'} after strategy callback settles, then releases exactly once',
      () async {
        final _Fixture fixture = await _Fixture.create(
          decision: ToolPolicyDecision.allow,
        );
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        final Completer<void> cleanupEntered = Completer<void>();
        final Completer<void> cleanupRelease = Completer<void>();
        late List<ExecutionEventRecord> cleanupEvidence;
        fixture.execution.onClose = () async {
          cleanupEvidence = fixture.run.journal.records;
          cleanupEntered.complete();
          await cleanupRelease.future;
        };
        Future<void> suspend() async {
          entered.complete();
          await release.future;
        }

        late Future<Object> mechanics;
        fixture.execution.beforeReturn = () async {
          final host = fixture.execution.host;
          final material = StrategyInferenceMaterial(input: const []);
          if (duringModel) {
            fixture.model.beforeSettlement = suspend;
            mechanics = host.invokeModel(material);
          } else {
            final turn = await host.invokeModel(material);
            fixture.tool.beforeTerminal = suspend;
            mechanics = host.processProposal(
              tools: turn.tools,
              proposal:
                  (turn.output.single as ModelToolProposalOutput).proposal,
            );
          }
          await entered.future;
        };

        await fixture.strategy.start();
        final records = fixture.run.journal.records;
        bool closed = false;
        final Future<void> closing = fixture.strategy.close();
        final Future<void> observed = closing.then((_) => closed = true);
        expect(fixture.strategy.close(), same(closing));
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(fixture.execution.closeCalls, 0);
        expect(fixture.run.journal.records, orderedEquals(records));
        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );

        release.complete();
        await mechanics;
        await cleanupEntered.future.timeout(const Duration(seconds: 1));
        expect(fixture.execution.closeCalls, 1);
        expect(closed, isFalse);
        expect(fixture.strategy.close(), same(closing));
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(fixture.execution.approvalCalls, 0);
        expect(
          fixture.events.skip(records.length).map((event) => event.runtimeType),
          [duringModel ? ModelInvocationSettled : ToolExecutionCompleted],
        );
        expect(cleanupEvidence, orderedEquals(fixture.run.journal.records));

        cleanupRelease.complete();
        await observed;
        expect(closed, isTrue);
        expect(fixture.strategy.close(), same(closing));
        await fixture.strategy.close();
        expect(fixture.execution.closeCalls, 1);
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.journal.records, orderedEquals(cleanupEvidence));
      },
    );

    test(
      'public fail and wrapper reentry reject active ${duringModel ? 'model' : 'tool'} work without losing terminal evidence',
      () async {
        final _Fixture fixture = await _Fixture.create();
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        Future<void> suspend() async {
          entered.complete();
          await release.future;
        }

        final Future<void> advancing;
        if (duringModel) {
          fixture.model.beforeSettlement = suspend;
          advancing = fixture.strategy.start();
        } else {
          await fixture.strategy.start();
          fixture.tool.beforeTerminal = suspend;
          advancing = fixture.strategy.resolveApproval(
            _decision(fixture.run, true),
          );
        }
        await entered.future;
        final List<ExecutionEventRecord> inFlight = fixture.run.journal.records;
        expect(fixture.run.state, RunState.running);
        expect(
          () => fixture.execution.host.fail(StateError('Premature failure')),
          throwsA(isA<InvalidRunOperation>()),
        );
        await expectLater(
          fixture.strategy.start(),
          throwsA(isA<InvalidRunOperation>()),
        );
        await expectLater(
          fixture.strategy.resolveApproval(
            ToolApprovalResolution(
              interruptionId: RunInterruptionId('run-authority-interruption-1'),
              toolInvocationId: ToolInvocationId('run-authority-tool-1'),
              approved: true,
            ),
          ),
          throwsA(isA<InvalidRunOperation>()),
        );
        expect(fixture.run.state, RunState.running);
        expect(fixture.run.failure, isNull);
        expect(fixture.run.journal.records, orderedEquals(inFlight));
        expect(fixture.model.requests, hasLength(1));
        expect(fixture.tool.executions, duringModel ? 0 : 1);
        expect(fixture.events.whereType<ModelOutputObserved>(), hasLength(1));
        expect(fixture.events.whereType<ToolExecutionCompleted>(), isEmpty);
        release.complete();
        await advancing;
        if (duringModel) {
          expect(fixture.run.state, RunState.waiting);
          await fixture.strategy.resolveApproval(_decision(fixture.run, true));
        }

        expect(fixture.run.state, RunState.completed);
        expect(fixture.tool.executions, 1);
        expect(
          fixture.events.whereType<ModelInvocationSettled>().single.settlement,
          ModelSettlement.completed,
        );
        expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(fixture.events.whereType<ToolExecutionStarted>(), hasLength(1));
        expect(
          fixture.events.whereType<ToolExecutionCompleted>().single.outcome,
          same(fixture.strategy.lastToolOutcome),
        );
        expect(
          fixture.strategy.lastToolOutcome!.disposition,
          ToolOutcomeDisposition.success,
        );
        expect(
          fixture.strategy.lastToolOutcome!.effectCertainty,
          EffectCertainty.knownOccurred,
        );
        expect(
          fixture.events.whereType<RunInterruptionResolved>(),
          hasLength(1),
        );
        expect(fixture.events.whereType<RunFailed>(), isEmpty);
        expect(
          fixture.events
              .map((ExecutionEvent event) => event.runtimeType)
              .toList()
              .sublist(inFlight.length),
          duringModel
              ? <Type>[
                  ModelInvocationSettled,
                  ToolInvocationPrepared,
                  ToolPolicyEvaluated,
                  RunInterrupted,
                  RunWaiting,
                  RunInterruptionResolved,
                  RunResumed,
                  ToolExecutionStarted,
                  ToolExecutionCompleted,
                  RunCompleted,
                ]
              : <Type>[ToolExecutionCompleted, RunCompleted],
        );
      },
    );
  }

  for (final bool duringApproval in <bool>[false, true]) {
    test(
      'wrapper catches retirement during strategy-owned async ${duringApproval ? 'resume' : 'start'}',
      () async {
        final _Fixture fixture = await _Fixture.create();
        final Completer<void> entered = Completer<void>();
        final Completer<void> release = Completer<void>();
        Future<void> suspend() async {
          entered.complete();
          await release.future;
        }

        final Future<void> advancing;
        if (duringApproval) {
          await fixture.strategy.start();
          fixture.execution.completeOnApproval = false;
          fixture.execution.beforeReturn = suspend;
          advancing = fixture.strategy.resolveApproval(
            _decision(fixture.run, true),
          );
        } else {
          fixture.execution.beforeReturn = suspend;
          advancing = fixture.strategy.start();
        }
        final Future<void> failed = expectLater(
          advancing,
          throwsA(isA<StaleExtensionBinding>()),
        );
        await entered.future;
        final RunState suspendedState = duringApproval
            ? RunState.running
            : RunState.waiting;
        final List<ExecutionEventRecord> settled = fixture.run.journal.records;
        expect(fixture.run.state, suspendedState);
        expect(
          fixture.events.whereType<ModelInvocationSettled>(),
          hasLength(1),
        );
        expect(
          fixture.events.whereType<ToolExecutionCompleted>(),
          hasLength(duringApproval ? 1 : 0),
        );
        await fixture.registration.close();
        int replacementCallbacks = 0;
        addTearDown(
          fixture.extensions
              .register(
                point: orchestrationStrategyContributions,
                id: _extensionId,
                value: OrchestrationStrategyContribution(
                  strategyId: _strategyId,
                  materialize: (OrchestrationStrategyHostContext context) {
                    replacementCallbacks++;
                    return _Execution(context.host);
                  },
                ),
              )
              .close,
        );
        expect(fixture.run.state, suspendedState);
        expect(fixture.run.failure, isNull);
        expect(fixture.run.journal.records, orderedEquals(settled));
        release.complete();
        await failed;

        expect(fixture.run.state, RunState.failed);
        expect(
          fixture.run.failure,
          isA<StaleExtensionBinding>().having(
            (StaleExtensionBinding error) => error.id,
            'retired generation',
            _extensionId,
          ),
        );
        expect(fixture.run.interruptions, isEmpty);
        expect(
          fixture.run.journal.records.take(settled.length),
          orderedEquals(settled),
        );
        expect(fixture.run.journal.records, hasLength(settled.length + 1));
        expect(fixture.events.last, isA<RunFailed>());
        expect(
          fixture.events.whereType<RunFailed>().single.error,
          same(fixture.run.failure),
        );
        expect(fixture.events.whereType<RunCompleted>(), isEmpty);
        expect(fixture.events.whereType<ModelInvocationFailed>(), isEmpty);
        expect(fixture.model.requests, hasLength(1));
        expect(fixture.tool.executions, duringApproval ? 1 : 0);
        expect(replacementCallbacks, 0);
        if (duringApproval) {
          expect(
            fixture.strategy.lastToolOutcome!.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(
            fixture.strategy.lastToolOutcome!.effectCertainty,
            EffectCertainty.knownOccurred,
          );
        } else {
          expect(fixture.strategy.lastToolOutcome, isNull);
        }
      },
    );
  }
}

final OrchestrationStrategyId _strategyId = OrchestrationStrategyId(
  'dev.adele.test.approval',
);
final ExtensionId _extensionId = ExtensionId(
  'dev.adele.test.approval.registration',
);

final class _Fixture {
  const _Fixture._(
    this.store,
    this.extensions,
    this.registration,
    this.strategy,
    this.execution,
    this.model,
    this.tool,
  );

  static Future<_Fixture> create({
    ToolPolicyDecision decision = ToolPolicyDecision.ask,
    FutureOr<void> Function(OrchestrationExecutionHost)? duringMaterialize,
    _Model? model,
    _Tool? tool,
  }) async {
    final ExtensionRegistry extensions = ExtensionRegistry();
    late _Execution execution;
    final ExtensionRegistration registration = extensions.register(
      point: orchestrationStrategyContributions,
      id: _extensionId,
      value: OrchestrationStrategyContribution(
        strategyId: _strategyId,
        materialize: (OrchestrationStrategyHostContext context) async {
          await duringMaterialize?.call(context.host);
          return execution = _Execution(context.host);
        },
      ),
    );
    addTearDown(registration.close);
    final OrchestrationTestLifecycle topology =
        await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('session-authority'),
        );
    final Session session = topology.createSession(_strategyId);
    model ??= _Model();
    tool ??= _Tool();
    final SessionOrchestrationRun strategy =
        await createSessionOrchestrationRun(
          maxModelInvocations: 8,
          lifecycle: topology.lifecycle,
          contextComposer: InferenceContextComposer(extensions),
          sessionId: session.id,
          runId: RunId('run-authority'),
          model: model,
          toolCatalog: _catalog(tool),
          policy: _Policy(decision),
        );
    return _Fixture._(
      topology.lifecycle.store,
      extensions,
      registration,
      strategy,
      execution,
      model,
      tool,
    );
  }

  final InMemoryProductStore store;
  final ExtensionRegistry extensions;
  final ExtensionRegistration registration;
  final SessionOrchestrationRun strategy;
  final _Execution execution;
  final _Model model;
  final _Tool tool;

  AgentRun get run => strategy.run;
  Iterable<ExecutionEvent> get events =>
      run.journal.records.map((ExecutionEventRecord record) => record.event);
}

final class _Execution implements OrchestrationExecution {
  _Execution(this.host);

  final OrchestrationExecutionHost host;
  ToolApprovalResolution Function(ToolApprovalResolution)? substituteResolution;
  Future<void> Function()? beforeProposal;
  Future<void> Function()? beforeReturn;
  bool completeOnApproval = true;
  int startCalls = 0;
  int approvalCalls = 0;
  int closeCalls = 0;
  Future<void> Function()? onClose;
  Future<void>? _closing;
  late StrategyModelTurn turn;

  @override
  Future<void> start() async {
    startCalls++;
    host.start();
    turn = await host.invokeModel(
      StrategyInferenceMaterial(input: const <SemanticModelInputItem>[]),
    );
    await beforeProposal?.call();
    await host.processProposal(
      tools: turn.tools,
      proposal: (turn.output.single as ModelToolProposalOutput).proposal,
    );
    await beforeReturn?.call();
  }

  @override
  Future<void> resolveApproval(ToolApprovalResolution resolution) async {
    approvalCalls++;
    await host.resolveApproval(
      substituteResolution?.call(resolution) ?? resolution,
    );
    if (completeOnApproval) host.complete();
    await beforeReturn?.call();
  }

  @override
  Future<void> close() {
    closeCalls++;
    return _closing ??= Future<void>.sync(() async {
      await onClose?.call();
    });
  }
}

final class _Model implements ModelPort {
  final List<SemanticModelRequest> requests = <SemanticModelRequest>[];
  Future<void> Function()? beforeSettlement;
  Stream<ModelEvent> Function(SemanticModelRequest)? events;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) =>
      events?.call(request) ?? _invoke(request);

  Stream<ModelEvent> _invoke(SemanticModelRequest request) async* {
    requests.add(request);
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: ModelToolProposalOutput(
        ProviderToolProposal(
          providerCallId: 'call-1',
          alias: 'test_tool',
          arguments: const <String, Object?>{},
        ),
      ),
    );
    await beforeSettlement?.call();
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

final class _Tool implements ToolExecutable {
  int executions = 0;
  Future<void> Function()? beforeTerminal;
  Future<void> Function()? beforeDescription;
  Stream<ToolExecutionEvent>? events;

  @override
  CanonicalToolArguments validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) => CanonicalToolArguments(proposedArguments);

  @override
  void validateBinding() {}

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    await beforeDescription?.call();
    return EffectDescription(
      effects: const <ToolEffect>[ToolEffect.fileMutation],
      targets: [
        EffectTarget(
          uri: Uri.parse('file:///test'),
          scope: FileSystemScope.workspace,
        ),
      ],
      summary: 'Test effect',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) => events ?? _execute(arguments, context);

  Stream<ToolExecutionEvent> _execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    executions++;
    await beforeTerminal?.call();
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Executed',
      ),
    );
  }
}

ToolCatalog _catalog(ToolExecutable tool) => ToolCatalog()
  ..register(
    ToolRegistration(
      definition: ToolDefinition(
        id: ToolId('dev.adele.test.tool'),
        description: 'Test',
      ),
      modelDefinition: ModelToolDefinition(
        alias: 'test_tool',
        description: 'Test',
        argumentsSchema: const <String, Object?>{},
      ),
      executable: tool,
    ),
  );

ToolApprovalResolution _decision(AgentRun run, bool approved) {
  final ToolApprovalInterruption interruption =
      run.interruptions.values.single as ToolApprovalInterruption;
  return ToolApprovalResolution(
    interruptionId: interruption.id,
    toolInvocationId: interruption.toolInvocationId,
    approved: approved,
  );
}

final class _ForgedToolSnapshot implements StrategyToolSnapshot {}

final class _Policy implements ToolPolicy {
  const _Policy(this.decision);

  final ToolPolicyDecision decision;

  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) => decision;
}
