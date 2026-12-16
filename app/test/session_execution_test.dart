import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/run_id_source.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/prepared_session_services.dart';
import 'package:adele_desktop/frontend/session_execution_bridge.dart';
import 'package:adele_desktop/frontend/session_execution_source.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:adele_desktop/ui/execution/pending_tool_approval.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/execution/session_execution_owners.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:contract_codegen/contract_codegen.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart' show $Value;
import 'package:dart_eval/stdlib/core.dart';
import 'package:filesystem_tools_plugin/filesystem_tools_plugin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

final _strategyId = OrchestrationStrategyId('dev.adele.test.execution');
final _providerId = ProviderId('dev.adele.test.execution-model');
final _fixtureModel = RunModelPreference(
  providerId: _providerId,
  modelId: 'fixture-model',
);
final _effectToolId = ToolId('dev.adele.test.effect');

Iterable<ExecutionEvent> _events(AgentRun run) =>
    run.journal.records.map((record) => record.event);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Fixture fixture;
  setUp(() async {
    fixture = await _Fixture.create();
    addTearDown(fixture.close);
  });

  ExtensionRegistration registerPolicy(
    String name,
    FutureOr<ToolAuthorizationDecision> Function(ToolAuthorizationRequest)
    evaluate,
  ) {
    final registration = fixture.runtime.extensions.register(
      point: toolAuthorizationPolicies,
      id: ExtensionId('dev.adele.test.authorization.$name'),
      value: ToolAuthorizationPolicyContribution(evaluate: evaluate),
    );
    addTearDown(registration.close);
    return registration;
  }

  Future<void> requireApprovalFor(ToolId toolId) async {
    await fixture.runtime.plugins.start(installationRoot: '');
    registerPolicy(
      'ask-for-tool',
      (request) => request.toolId == toolId
          ? ToolAuthorizationDecision.ask
          : ToolAuthorizationDecision.abstain,
    );
  }

  SessionFeedbackReceipt receipt({
    String id = 'review',
    String occurrence = 'entry-0',
  }) => SessionFeedbackReceipt(
    submissionId: id,
    sessionId: fixture.session.id.value,
    occurrenceId: occurrence,
  );

  test(
    'feedback admission is synchronous and duplicate scheduling maps one Run',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.materialization = Completer<void>();
      fixture.selectModel();
      final controller = fixture.owners().getOrCreate(fixture.session);
      final expected = fixture.runtime.lifecycle.resolveSessionStrategy(
        fixture.session.id,
      );
      final feedback = receipt();
      final scheduling = controller.startRun(
        expectedStrategy: expected,
        expectedFeedback: feedback,
      );
      final admission = controller.feedbackRunFor(feedback)!;
      expect(admission.state, SessionFeedbackRunAdmissionState.preparing);
      expect(fixture.executions, isEmpty);
      expect(await scheduling, admission.runId);
      expect(
        await controller.startRun(
          expectedStrategy: expected,
          expectedFeedback: receipt(),
        ),
        admission.runId,
      );
      await expectLater(
        controller.startRun(
          expectedFeedback: receipt(id: 'other', occurrence: 'entry-1'),
        ),
        throwsStateError,
      );
      await fixture.materializing.future;
      expect(fixture.expectedFeedback.single, same(feedback));
      fixture.materialization!.complete();
      await admission.preparationSettled;
      expect(admission.state, SessionFeedbackRunAdmissionState.associated);
      final advancing = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('review');
      call.settle();
      await advancing;
      expect(controller.pendingApproval, isNotNull);
      expect(admission.state, SessionFeedbackRunAdmissionState.started);
      expect(
        await controller.startRun(expectedFeedback: receipt()),
        admission.runId,
      );
      await expectLater(controller.startRun(), throwsStateError);
      await expectLater(
        controller.startRun(
          expectedFeedback: receipt(id: 'other', occurrence: 'entry-1'),
        ),
        throwsStateError,
      );
      await fixture.modelRegistration.close();
      await fixture.strategy.close();
      expect(controller.canStart, isFalse);
      expect(
        await controller.startRun(
          expectedStrategy: expected,
          expectedFeedback: receipt(),
        ),
        admission.runId,
      );
      await controller.close();
      expect(controller.feedbackRunFor(receipt()), same(admission));
      expect(
        await controller.startRun(expectedFeedback: receipt()),
        admission.runId,
      );
      expect(fixture.ids.values, [admission.runId]);
      expect(fixture.tool.executions, 0);
    },
  );

  test(
    'unrelated retained execution blocks fresh feedback admission',
    () async {
      final controller = fixture.controller();
      final release = fixture.runtime.lifecycle.retainSessionExecution(
        fixture.session,
      );
      addTearDown(release);
      await expectLater(
        controller.startRun(expectedFeedback: receipt()),
        throwsStateError,
      );
      expect(controller.feedbackRunFor(receipt()), isNull);
      expect(fixture.ids.values, isEmpty);
      expect(fixture.model.calls, isEmpty);
    },
  );

  test(
    'feedback preparation failures permit only explicit proven-safe retry',
    () async {
      fixture.tool.materializeGate = Completer<void>();
      final controller = fixture.controller();
      final expected = controller.strategy!;
      final feedback = receipt();
      final first = await controller.startRun(
        expectedStrategy: expected,
        expectedFeedback: feedback,
      );
      final admission = controller.feedbackRunFor(feedback)!;
      await fixture.tool.materializing.future;
      fixture.tool.materializeGate!.completeError(
        StateError('Tools unavailable.'),
      );
      await admission.preparationSettled;
      expect(
        admission.state,
        SessionFeedbackRunAdmissionState.failedBeforeAssociation,
      );
      expect(fixture.executions, isEmpty);
      expect(fixture.model.calls, isEmpty);
      expect(await controller.startRun(expectedFeedback: receipt()), first);
      expect(controller.feedbackRunFor(receipt()), same(admission));
      fixture.tool.materializeGate = null;
      final second = await controller.retryFeedbackRun(
        receipt: feedback,
        expectedStrategy: expected,
      );
      expect(second, isNot(first));
      final retried = controller.feedbackRunFor(feedback)!;
      expect(retried, isNot(same(admission)));
      expect(retried.runId, second);
      final advancing = controller.activeRunFuture!;
      (await fixture.model.callAt(0)).settle();
      await advancing;
      expect(retried.state, SessionFeedbackRunAdmissionState.started);
      expect(fixture.ids.values, [first, second]);
    },
  );

  test(
    'required instruction capture fails before feedback association',
    () async {
      final sourceId = ExtensionId('dev.adele.test.feedback.instructions');
      final source = fixture.runtime.extensions.register(
        point: inferenceContextSources,
        id: sourceId,
        value: InferenceContextSourceContribution.runBound(
          failureMode: InferenceContextFailureMode.required,
          captureRun: (_, _) async =>
              throw StateError('Instructions unavailable.'),
        ),
      );
      addTearDown(source.close);
      final controller = fixture.controller();
      final feedback = receipt();
      final id = await controller.startRun(expectedFeedback: feedback);
      final admission = controller.feedbackRunFor(feedback)!;
      await admission.preparationSettled;
      expect(
        admission.state,
        SessionFeedbackRunAdmissionState.failedBeforeAssociation,
      );
      expect(
        admission.failure,
        isA<InferenceContextSourceFailed>().having(
          (e) => e.sourceId,
          'source',
          sourceId,
        ),
      );
      expect(fixture.materializing.isCompleted, isFalse);
      expect(fixture.model.calls, isEmpty);
      expect(fixture.tool.executions, 0);
      expect(fixture.runtime.store.runRecord(id), isNull);
      expect(
        fixture.runtime.lifecycle.hasSessionExecution(fixture.session),
        isFalse,
      );
    },
  );

  for (final retire in [false, true]) {
    test(
      'feedback materialization uncertainty never reschedules (retire=$retire)',
      () async {
        fixture.materialization = Completer<void>();
        final controller = fixture.controller();
        final expected = controller.strategy!;
        final feedback = receipt();
        final id = await controller.startRun(
          expectedStrategy: expected,
          expectedFeedback: feedback,
        );
        final admission = controller.feedbackRunFor(feedback)!;
        await fixture.materializing.future;
        if (retire) {
          await fixture.strategy.close();
          fixture.strategy = fixture.registerStrategy();
          fixture.materialization!.complete();
        } else {
          fixture.materialization!.completeError(
            StateError('Association acknowledgement lost.'),
          );
        }
        await admission.preparationSettled;
        expect(admission.state, SessionFeedbackRunAdmissionState.uncertain);
        expect(admission.failure, isNotNull);
        expect(
          await controller.startRun(
            expectedStrategy: expected,
            expectedFeedback: receipt(),
          ),
          id,
        );
        expect(
          await controller.retryFeedbackRun(
            receipt: receipt(),
            expectedStrategy: expected,
          ),
          id,
        );
        expect(fixture.ids.values, [id]);
        expect(fixture.model.calls, isEmpty);
      },
    );
  }

  test(
    'association survives startup rejection without terminal Run evidence',
    () async {
      fixture.gatesFor(fixture.session).startError = StateError(
        'Start rejected.',
      );
      final controller = fixture.controller();
      final feedback = receipt();
      final id = await controller.startRun(expectedFeedback: feedback);
      final advancing = controller.activeRunFuture!;
      final admission = controller.feedbackRunFor(feedback)!;
      await advancing;
      expect(admission.state, SessionFeedbackRunAdmissionState.associated);
      expect(fixture.runtime.store.runRecord(id), isNull);
      expect(fixture.model.calls, isEmpty);
      expect(
        await controller.retryFeedbackRun(
          receipt: feedback,
          expectedStrategy: controller.strategy!,
        ),
        id,
      );
      expect(fixture.ids.values, [id]);
    },
  );

  test(
    'feedback state notification does not require model or materialization',
    () async {
      final owners = fixture.owners();
      final controller = owners.getOrCreate(fixture.session);
      final feedback = receipt();
      final before = controller.sessionStateRevision;
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.notifySessionStateChanged();
      expect(controller.sessionStateRevision, before + 1);
      expect(notifications, 1);
      await expectLater(
        controller.startRun(expectedFeedback: feedback),
        throwsStateError,
      );
      expect(controller.feedbackRunFor(feedback), isNull);
      expect(fixture.ids.values, isEmpty);
      expect(fixture.executions, isEmpty);
      await owners.close();
      controller.notifySessionStateChanged();
      expect(controller.sessionStateRevision, before + 1);
    },
  );

  test(
    'controllers share runtime Run IDs unless explicitly overridden',
    () async {
      for (var index = 0; index < 2; index++) {
        final controller = fixture.controller();
        final id = await controller.startRun();
        final advancing = controller.activeRunFuture!;
        (await fixture.model.callAt(index)).settle();
        await advancing;
        expect(id, RunId('execution-${index + 1}'));
        expect(
          fixture.runtime.store.runRecord(id)!.state,
          RunTerminalState.completed,
        );
        await controller.close();
      }
      expect(
        fixture.runtime.store.runsForSession(fixture.session.id),
        hasLength(2),
      );
      final override = MonotonicRunIdSource(seed: 'override');
      final controller = fixture.controller(runIds: override);
      final id = await controller.startRun();
      final advancing = controller.activeRunFuture!;
      (await fixture.model.callAt(2)).settle();
      await advancing;
      expect(id, RunId('run-override-1'));
      expect(fixture.ids.values, hasLength(2));
    },
  );

  test(
    'Session routing identity survives Runs while affinity state resets',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.selectModel();
      final owners = fixture.owners();
      final controller = owners.getOrCreate(fixture.session);
      String? routingId;
      for (var runIndex = 0; runIndex < 2; runIndex++) {
        expect(owners.getOrCreate(fixture.session), same(controller));
        final runId = await controller.startRun();
        final starting = controller.activeRunFuture!;
        final first = await fixture.model.callAt(runIndex * 2);
        final firstAffinity = first.request['affinity']! as Map;
        routingId ??= firstAffinity['id']! as String;
        expect(
          firstAffinity['id'] == routingId,
          isTrue,
          reason:
              'One live Session controller must keep its routing identity across Runs.',
        );
        expect(firstAffinity['state'], isNull);
        expect(first.request['nativeState'], isNull);
        final state = <String, Object?>{
          'kind': 'fixture-routing-state',
          'compatibility': <String, Object?>{},
          'data': {'token': 'T${runIndex + 1}'},
        };
        first.propose('run-$runIndex');
        first.settle(affinityState: state);
        await starting;
        expect(controller.currentRun!.run.state, RunState.waiting);

        // Presentation departure must not discard the controller or Run state.
        final view = SessionExecutionPresentationSource(
          controller: controller,
          extensions: fixture.runtime.extensions,
          isActive: () => true,
          inspect: (_, _) => false,
        );
        view.invalidate();
        expect(owners.getOrCreate(fixture.session), same(controller));
        expect(
          controller.resolveApproval(
            controller.pendingApproval!,
            approved: true,
          ),
          isTrue,
        );
        final resuming = controller.activeRunFuture!;
        final continuation = await fixture.model.callAt(runIndex * 2 + 1);
        final nextAffinity = continuation.request['affinity']! as Map;
        expect(nextAffinity['id'] == routingId, isTrue);
        expect(nextAffinity['state'], state);
        continuation.settle(affinityState: state);
        await resuming;
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(controller.currentRun!.run.id, runId);
        for (final model in controller.activityForRun(runId)!.models) {
          expect(model.metadata!.providerNativeState, isNull);
        }
      }

      final otherSession = fixture.anotherSession();
      final other = owners.getOrCreate(otherSession);
      await other.startRun();
      final advancing = other.activeRunFuture!;
      final call = await fixture.model.callFor(otherSession);
      final affinity = call.request['affinity']! as Map;
      expect(affinity['id'] == routingId, isFalse);
      expect(affinity['state'], isNull);
      call.settle();
      await advancing;
      expect(other.currentRun!.run.state, RunState.completed);
      expect(owners.lookup(fixture.session), same(controller));
      expect(owners.length, 2);
    },
  );

  group('Run model preference', () {
    final alternateId = ProviderId('dev.adele.test.alternate-model');

    RunModelPreference choice(
      ProviderId provider,
      String model, [
      ModelReasoningEffort? effort,
    ]) => RunModelPreference(
      providerId: provider,
      modelId: model,
      reasoningEffort: effort,
    );

    ExtensionRegistration registerSource(
      Future<RunModelPreference?> Function(Session, RunId) capture, {
      String name = 'source',
    }) {
      final source = fixture.runtime.extensions.register(
        point: runModelPreferencesExtensionPoint,
        id: ExtensionId('dev.adele.test.preference.$name'),
        value: RunModelPreferenceContribution(captureRun: capture),
      );
      addTearDown(source.close);
      return source;
    }

    ({
      ExtensionRegistration source,
      Future<void> entered,
      Completer<RunModelPreference?> result,
    })
    pendingCapture() {
      final entered = Completer<void>();
      final result = Completer<RunModelPreference?>();
      final source = registerSource((_, _) {
        entered.complete();
        return result.future;
      });
      addTearDown(() {
        if (!result.isCompleted) result.complete(null);
      });
      return (source: source, entered: entered.future, result: result);
    }

    void expectFailedPreparation(SessionExecutionController controller) {
      final admission = controller.feedbackRunFor(receipt())!;
      expect(
        admission.state,
        SessionFeedbackRunAdmissionState.failedBeforeAssociation,
      );
      expect(admission.failure, isNotNull);
      expect(controller.stateForRun(admission.runId), RunState.failed);
      expect(fixture.materializing.isCompleted, isFalse);
      expect(fixture.tool.materializing.isCompleted, isFalse);
      expect(fixture.models.expand((model) => model.calls), isEmpty);
      expect(fixture.runtime.store.runRecord(admission.runId), isNull);
      expect(
        fixture.runtime.lifecycle.hasSessionExecution(fixture.session),
        isFalse,
      );
    }

    for (final unopinionated in [true, false]) {
      test(
        '${unopinionated ? 'null' : 'contributed'} capture with usable direct configuration',
        () async {
          final alternate = _ModelChannel();
          addTearDown(
            fixture.registerModel(alternate, providerId: alternateId).close,
          );
          registerSource(
            (_, _) async =>
                unopinionated ? null : choice(alternateId, 'chosen'),
          );
          final controller = fixture.controller();
          await controller.startRun();
          final advancing = controller.activeRunFuture!;
          final call = await (unopinionated ? fixture.model : alternate).callAt(
            0,
          );
          expect(
            call.request['model'],
            unopinionated ? 'fixture-model' : 'chosen',
          );
          expect(call.request['reasoningEffort'], isNull);
          call.settle();
          await advancing;
          expect((unopinionated ? alternate : fixture.model).calls, isEmpty);
          expect(controller.currentRun!.run.state, RunState.completed);
        },
      );
    }

    for (final (problem, diagnostic) in [
      ('invalid', 'malformed'),
      ('conflict', 'conflicting'),
      ('failed', 'could not read'),
      ('missing provider', 'not registered'),
      ('unavailable endpoint', 'endpoint is unavailable'),
      ('null without direct model', 'Select a Model Preset'),
    ]) {
      test(
        '$problem fails preparation without substituting a provider',
        () async {
          if (problem == 'unavailable endpoint') {
            var available = true;
            addTearDown(
              fixture
                  .registerModel(
                    _ModelChannel(),
                    providerId: alternateId,
                    isAvailable: () => available,
                  )
                  .close,
            );
            available = false;
          }
          var captures = 0;
          Future<RunModelPreference?> capture(Session _, RunId _) async {
            captures++;
            return switch (problem) {
              'failed' => throw StateError('private source diagnostic'),
              'invalid' => choice(_providerId, ' '),
              'null without direct model' => null,
              _ => choice(alternateId, 'alternate'),
            };
          }

          registerSource(capture);
          if (problem == 'conflict') registerSource(capture, name: 'another');
          // Even a usable direct model cannot mask a broken contribution.
          final controller = problem == 'null without direct model'
              ? fixture.owners().getOrCreate(fixture.session)
              : fixture.controller();
          final id = await controller.startRun(expectedFeedback: receipt());
          await controller.feedbackRunFor(receipt())!.preparationSettled;
          expectFailedPreparation(controller);
          expect(controller.failureMessage, contains(diagnostic));
          expect(
            controller.failureMessage,
            isNot(contains('private source diagnostic')),
          );
          expect(captures, problem == 'conflict' ? 0 : 1);
          if (problem == 'missing provider') {
            addTearDown(
              fixture
                  .registerModel(_ModelChannel(), providerId: alternateId)
                  .close,
            );
          }
          expect(await controller.startRun(expectedFeedback: receipt()), id);
          expect(fixture.ids.values, [id]);
          expectFailedPreparation(controller);
        },
      );
    }

    for (final duringCapture in [false, true]) {
      test(
        '${duringCapture ? 'source replacement during capture' : 'source loss after admission'} does not retarget',
        () async {
          final pending = pendingCapture();
          final controller = fixture.controller();
          final accepted = controller.startRun(expectedFeedback: receipt());
          final admission = controller.feedbackRunFor(receipt())!;
          if (duringCapture) await pending.entered;
          final retirement = pending.source.close();
          var replacementCalls = 0;
          void replace() => registerSource((_, _) async {
            replacementCalls++;
            return choice(_providerId, 'replacement');
          });
          if (duringCapture) replace();
          await retirement;
          // Even stale "no opinion" cannot authorize direct use.
          pending.result.complete(null);
          expect(await accepted, admission.runId);
          await admission.preparationSettled;
          expectFailedPreparation(controller);
          expect(replacementCalls, 0);

          if (!duringCapture) replace();
          final retry = await controller.retryFeedbackRun(
            receipt: receipt(),
            expectedStrategy: controller.strategy!,
          );
          final advancing = controller.activeRunFuture!;
          final call = await fixture.model.callAt(0);
          expect(call.request['model'], 'replacement');
          call.settle();
          await advancing;
          expect(replacementCalls, 1);
          expect(fixture.ids.values, [admission.runId, retry]);
        },
      );
    }

    for (final hardExit in [false, true]) {
      test(
        'pending capture owns the Session until ${hardExit ? 'exit fencing' : 'graceful settlement'}',
        () async {
          final pending = pendingCapture();
          final owners = fixture.owners();
          final controller = owners.getOrCreate(fixture.session);
          final rival = fixture.controller();
          final accepted = controller.startRun(expectedFeedback: receipt());
          final admission = controller.feedbackRunFor(receipt())!;
          // No await yet: both the local owner and independent callers see occupancy.
          expect(owners.statusFor(fixture.session), 'preparing');
          expect(owners.hasActiveWork, isTrue);
          expect(admission.state, SessionFeedbackRunAdmissionState.preparing);
          expect(
            fixture.runtime.lifecycle.hasSessionExecution(fixture.session),
            isTrue,
          );
          await expectLater(rival.startRun(), throwsStateError);
          await pending.entered;
          final id = await accepted;
          expect(id, admission.runId);
          expect(fixture.ids.values, [id]);
          expect(fixture.tool.materializing.isCompleted, isFalse);
          var closed = false;
          final closing = owners.close().then((_) => closed = true);
          if (hardExit) {
            owners.interruptForApplicationExit();
            await fixture.runtime
                .close(); // Runtime may retire while capture is pending.
          }
          expect(controller.isClosed, isTrue);
          if (!hardExit) {
            await Future<void>.delayed(Duration.zero);
            expect(closed, isFalse);
          }
          pending.result.complete(choice(_providerId, 'captured'));
          await closing;
          expect(owners.hasActiveWork, isFalse);
          expect(controller.currentRun, isNull);
          expect(controller.activitySnapshots, isEmpty);
          expect(
            admission.state,
            SessionFeedbackRunAdmissionState.failedBeforeAssociation,
          );
          expect(fixture.tool.materializing.isCompleted, isFalse);
          expect(fixture.materializing.isCompleted, isFalse);
          expect(fixture.model.calls, isEmpty);
          expect(fixture.runtime.store.runRecord(id), isNull);
          if (!hardExit) {
            expect(
              fixture.runtime.lifecycle.hasSessionExecution(fixture.session),
              isFalse,
            );
          }
        },
      );
    }

    for (final scenario in [
      'compatible',
      'not opted in',
      'mixed owners',
      'shortened completed exchange',
      'different model',
      'different provider',
      'replaced',
      'retired after read',
      'foreign Session',
      'unread',
      'altered input',
      'oversized native',
    ]) {
      test('historical replay boundary: $scenario', () async {
        await fixture.runtime.plugins.start(installationRoot: '');
        var choiceNow = _fixtureModel;
        registerSource((_, _) async => choiceNow);
        final controller = fixture.controller();
        final shortened = scenario == 'shortened completed exchange';
        final multiple = scenario == 'mixed owners' || shortened;
        final prior = await controller.startRun();
        final advancing = controller.activeRunFuture!;
        final first = await fixture.model.callAt(0);
        if (scenario == 'oversized native') {
          for (var i = 0; i < 9; i++) {
            first.native(opaque: 'x' * (1024 * 1024));
          }
        } else {
          first.native();
        }
        first.answer();
        if (multiple) first.propose('rejected', alias: 'missing_tool');
        first.settle(
          replayScope: scenario == 'not opted in' ? null : 'private-owner',
        );
        if (multiple) {
          (await fixture.model.callAt(1))
            ..answer()
            ..settle(replayScope: shortened ? 'private-owner' : 'other-owner');
        }
        await advancing;
        expect(controller.currentRun!.run.state, RunState.completed);
        final snapshot = fixture.runtime.lifecycle.runActivity(prior)!;

        var channel = fixture.model;
        if (scenario == 'different model') {
          choiceNow = choice(_providerId, 'other');
        }
        if (scenario == 'different provider') {
          channel = _ModelChannel();
          addTearDown(
            fixture.registerModel(channel, providerId: alternateId).close,
          );
          choiceNow = choice(alternateId, _fixtureModel.modelId);
        }
        void replace() {
          channel = _ModelChannel();
          fixture.modelRegistration = fixture.registerModel(channel);
        }

        if (scenario == 'replaced') {
          await fixture.modelRegistration.close();
          replace();
        }
        final foreign = scenario == 'foreign Session';
        final target = foreign ? fixture.anotherSession() : fixture.session;
        final next = foreign ? fixture.controller(session: target) : controller;
        final before = channel.calls.length;
        final denied = foreign || scenario == 'unread';
        final fails = [
          'altered input',
          'shortened completed exchange',
          'retired after read',
          'oversized native',
        ].contains(scenario);
        Object? error;
        fixture.gatesFor(target).onStart = (host) async {
          host.start();
          if (foreign) {
            await expectLater(
              host.readHistoricalRun(prior),
              throwsA(isA<HistoricalRunEvidenceFailure>()),
            );
          } else if (scenario != 'unread') {
            final history = await host.readHistoricalRun(prior);
            final json = jsonEncode(history.toJson());
            expect(json, isNot(contains('private-replay-data')));
            expect(json, isNot(contains('private-owner')));
          }
          if (scenario == 'retired after read') {
            await fixture.modelRegistration.close();
            replace();
          }
          final material = StrategyInferenceMaterial(
            input: [
              SemanticMessageInput(
                role: SemanticMessageRole.assistant,
                content: scenario == 'altered input' ? 'Wrong' : 'Answer',
              ),
              if (multiple) ...[
                SemanticToolProposalInput(
                  proposal: snapshot.rejectedProposals.single.proposal,
                ),
                ...fixture.executions.first.outcomes,
                SemanticMessageInput(
                  role: SemanticMessageRole.assistant,
                  content: 'Answer',
                ),
              ],
              SemanticMessageInput(
                role: SemanticMessageRole.user,
                content: 'Next',
              ),
            ],
            historicalExchanges: [
              (
                runId: prior,
                inputIndex: 0,
                throughSequence: shortened
                    ? snapshot.rejectedProposals.single.sequence
                    : snapshot.models.last.terminalSequence!,
              ),
            ],
          );
          if (denied) {
            await expectLater(
              host.invokeModel(material),
              throwsA(isA<InvalidRunOperation>()),
            );
          } else {
            error = (await host.invokeModel(material)).failure;
          }
          host.complete();
        };
        await next.startRun();
        final settled = next.activeRunFuture!;
        if (!denied && !fails) {
          final call = await channel.callAt(before);
          final replay = call.request['historicalReplay']! as List;
          if (scenario == 'compatible') {
            expect((replay.single as Map)['scope'], 'private-owner');
            expect(jsonEncode(replay), contains('private-replay-data'));
          } else {
            expect(replay, isEmpty);
          }
          expect(jsonEncode(call.request['input']), contains('Answer'));
          expect(
            jsonEncode(call.request['input']),
            isNot(contains('native-fixture')),
          );
          expect(call.request['nativeState'], isNull);
          call.settle();
        }
        await settled;
        expect(next.currentRun!.run.state, RunState.completed);
        if (denied || fails) {
          expect(fixture.model.calls, hasLength(multiple ? 2 : 1));
          if (channel != fixture.model) expect(channel.calls, isEmpty);
        }
        expect(error, switch (scenario) {
          'altered input' ||
          'shortened completed exchange' => isA<InvalidRunOperation>(),
          'retired after read' => isA<ProviderUnavailable>(),
          'oversized native' => isA<ModelInvocationContractException>(),
          _ => isNull,
        });
        expect(fixture.tool.executions, 0);
      });
    }

    for (final scenario in [
      'failed before next invocation',
      'cancelled',
      'missing scope',
      'mixed scopes',
      'replaced registration',
      'excluded failed invocation',
      'excluded partial batch',
      'inside model',
      'inside batch',
      'unresolved proposal',
      'uncommitted answer',
      'unrelated occurrence',
      'changed disposition',
      'changed certainty',
      'changed result',
      'reversed replies',
      'overlapping selections',
    ]) {
      test('historical replay of unsuccessful prefix: $scenario', () async {
        await fixture.runtime.plugins.start(installationRoot: '');
        registerPolicy('permit', (_) => ToolAuthorizationDecision.allow);
        final controller = fixture.controller();
        final gates = fixture.gatesFor(fixture.session);
        final model = fixture.model;
        final partial =
            scenario == 'excluded partial batch' ||
            scenario == 'unresolved proposal';
        final suffix =
            partial ||
            scenario == 'excluded failed invocation' ||
            scenario == 'uncommitted answer';
        final input = <SemanticModelInputItem>[];
        gates.onStart = (host) async {
          host.start();
          for (var i = 0; i < (suffix ? 3 : 2); i++) {
            final turn = await host.invokeModel(
              StrategyInferenceMaterial(input: input),
            );
            if (turn.failure case final failure?) {
              host.fail(failure);
              return;
            }
            for (final output in turn.output) {
              switch (output) {
                case ModelToolProposalOutput(:final proposal):
                  input.add(SemanticToolProposalInput(proposal: proposal));
                case ModelTextOutput(:final content):
                  input.add(
                    SemanticMessageInput(
                      role: SemanticMessageRole.assistant,
                      content: content,
                    ),
                  );
                case ModelNativeOutput():
                  break;
              }
            }
            final proposals = turn.output.whereType<ModelToolProposalOutput>();
            final reversed = scenario == 'reversed replies' && i == 1;
            final replies = <SemanticModelInputItem>[];
            for (final item
                in reversed ? proposals.toList().reversed : proposals) {
              if (item.proposal.providerCallId == 'pending') break;
              final result = await host.processProposal(
                tools: turn.tools,
                proposal: item.proposal,
              );
              replies.add((result as StrategyToolContinuation).item);
            }
            // Matching content cannot justify a different occurrence order.
            input.addAll(reversed ? replies.reversed : replies);
          }
          if (scenario == 'cancelled') {
            controller.currentRun!.run.cancel();
          } else {
            host.fail(StateError('Stopped after processing tools.'));
          }
        };
        final prior = await controller.startRun();
        final advancing = controller.activeRunFuture!;
        (await model.callAt(0))
          ..native(opaque: 'first-private')
          ..propose('effect')
          ..answer()
          ..settle(replayScope: 'owner');
        (await model.callAt(1))
          ..propose('unknown', alias: 'missing_tool')
          ..native(opaque: 'second-private')
          ..propose('second', alias: 'missing_tool')
          ..settle(
            replayScope: switch (scenario) {
              'missing scope' => null,
              'mixed scopes' => 'different',
              _ => 'owner',
            },
          );
        if (suffix) {
          final last = await model.callAt(2);
          last.native(opaque: 'excluded-private');
          if (partial) {
            last.propose('resolved', alias: 'missing_tool');
            last.propose('pending');
          } else {
            last.answer();
          }
          final fails = scenario == 'excluded failed invocation';
          last.settle(fails: fails, replayScope: fails ? null : 'owner');
        }
        await advancing;
        final activity = fixture.runtime.lifecycle.runActivity(prior)!;
        expect(
          activity.state,
          scenario == 'cancelled' ? RunState.cancelled : RunState.failed,
        );
        expect(fixture.tool.executions, 1);
        final through = activity.rejectedProposals[1].sequence;
        final cutoff = switch (scenario) {
          'inside model' => activity.models[1].outputs.last.sequence,
          'inside batch' => activity.rejectedProposals.first.sequence,
          'unresolved proposal' => activity.rejectedProposals.last.sequence,
          'uncommitted answer' => activity.models.last.terminalSequence!,
          'unrelated occurrence' => activity.tools.single.preparedSequence,
          _ => through,
        };
        if (scenario.startsWith('changed')) {
          input[2] = SemanticToolOutcomeInput(
            providerCallId: 'effect',
            outcome: ToolOutcome(
              disposition: scenario == 'changed disposition'
                  ? ToolOutcomeDisposition.indeterminate
                  : ToolOutcomeDisposition.success,
              effectCertainty: scenario == 'changed certainty'
                  ? EffectCertainty.uncertain
                  : EffectCertainty.knownOccurred,
              modelContent: scenario == 'changed result'
                  ? 'Wrong'
                  : 'Executed fixture effect',
            ),
          );
        }
        // A second, independently selectable answer matches position 1 exactly,
        // but that occurrence already belongs to the first batch.
        RunId? other;
        if (scenario == 'overlapping selections') {
          gates.onStart = null;
          other = await controller.startRun();
          final answering = controller.activeRunFuture!;
          (await model.callAt(2))
            ..answer()
            ..settle(replayScope: 'owner');
          await answering;
        }
        var channel = model;
        if (scenario == 'replaced registration') {
          await fixture.modelRegistration.close();
          channel = _ModelChannel();
          fixture.modelRegistration = fixture.registerModel(channel);
        }
        final before = channel.calls.length;
        Object? failure;
        gates.onStart = (host) async {
          host.start();
          final evidence = await host.readHistoricalRun(prior);
          expect(jsonEncode(evidence.toJson()), isNot(contains('-private')));
          final selections = <HistoricalExchange>[
            (runId: prior, inputIndex: 0, throughSequence: cutoff),
          ];
          if (other case final id?) {
            final answer = await host.readHistoricalRun(id);
            selections.add((
              runId: id,
              inputIndex: 1,
              throughSequence: answer.activity.models.single.terminalSequence!,
            ));
          }
          failure = (await host.invokeModel(
            StrategyInferenceMaterial(
              input: scenario == 'excluded partial batch'
                  ? input.take(7)
                  : input,
              historicalExchanges: selections,
            ),
          )).failure;
          host.complete();
        };
        await controller.startRun();
        final settled = controller.activeRunFuture!;
        final invalid =
            cutoff != through ||
            other != null ||
            scenario == 'reversed replies' ||
            scenario.startsWith('changed');
        if (!invalid) {
          final call = await channel.callAt(before);
          final replay = call.request['historicalReplay']! as List;
          if ([
            'mixed scopes',
            'missing scope',
            'replaced registration',
          ].contains(scenario)) {
            expect(replay, isEmpty);
          } else {
            expect(jsonEncode(replay.single), contains('first-private'));
            expect(jsonEncode(replay.single), contains('second-private'));
          }
          expect(jsonEncode(call.request), isNot(contains('excluded-private')));
          expect(call.request['input'], hasLength(7));
          expect(call.request['nativeState'], isNull);
          call.settle();
        }
        await settled;
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(failure, invalid ? isA<InvalidRunOperation>() : isNull);
        expect(channel.calls, hasLength(before + (invalid ? 0 : 1)));
        expect(fixture.tool.executions, 1);
      });
    }

    test(
      'chosen requests survive approval; later Runs isolate model and provider generations',
      () async {
        await requireApprovalFor(_effectToolId);
        final alternate = _ModelChannel();
        final provider = fixture.registerModel(
          alternate,
          providerId: alternateId,
        );
        addTearDown(provider.close);
        final captures = <(Session, RunId)>[];
        var preference = choice(alternateId, 'one', ModelReasoningEffort.high);
        Future<RunModelPreference?> capture(
          Session session,
          RunId runId,
        ) async {
          captures.add((session, runId));
          return preference;
        }

        final source = registerSource(capture);
        final controller = fixture.owners().getOrCreate(fixture.session);
        expect(controller.canStart, isTrue);
        expect(captures, isEmpty); // Availability reads do not call the source.
        final firstRun = await controller.startRun();
        final starting = controller.activeRunFuture!;
        final first = await alternate.callAt(0);
        final affinity = first.request['affinity']! as Map;
        final route = affinity['id']! as String;
        expect(affinity['state'], isNull);
        expect(first.request['model'], 'one');
        expect(first.request['reasoningEffort'], 'high');
        const state = {
          'kind': 'test.route',
          'compatibility': <String, Object?>{},
          'data': {'token': 'first'},
        };
        first.propose('approval');
        first.settle(affinityState: state);
        await starting;
        // Both the contribution generation and its answer can change during a wait.
        await source.close();
        preference = choice(_providerId, 'next', ModelReasoningEffort.none);
        registerSource(capture);
        expect(
          controller.resolveApproval(
            controller.pendingApproval!,
            approved: true,
          ),
          isTrue,
        );
        final resuming = controller.activeRunFuture!;
        final continuation = await alternate.callAt(1);
        expect(continuation.request['model'], 'one');
        expect(continuation.request['reasoningEffort'], 'high');
        expect(continuation.request['affinity'], {'id': route, 'state': state});
        expect(continuation.outcomes.single['status'], 'success');
        continuation.settle(affinityState: state);
        await resuming;
        expect(captures, [(fixture.session, firstRun)]);
        expect(fixture.model.calls, isEmpty);

        Future<String> laterRoute(_ModelChannel channel, int index) async {
          final run = await controller.startRun();
          final advancing = controller.activeRunFuture!;
          final call = await channel.callAt(index);
          expect(call.request['model'], preference.modelId);
          expect(
            call.request['reasoningEffort'],
            preference.reasoningEffort?.name,
          );
          final next = call.request['affinity']! as Map;
          expect(next['state'], isNull);
          call.settle(affinityState: state);
          await advancing;
          expect(captures.last, (fixture.session, run));
          expect(controller.currentRun!.run.state, RunState.completed);
          return next['id']! as String;
        }

        final newProvider = await laterRoute(fixture.model, 0);
        expect(newProvider, isNot(route));
        preference = choice(_providerId, 'two', ModelReasoningEffort.none);
        final newModel = await laterRoute(fixture.model, 1);
        expect(newModel, isNot(newProvider));
        await fixture.modelRegistration.close();
        final replacement = _ModelChannel();
        fixture.modelRegistration = fixture.registerModel(replacement);
        final newGeneration = await laterRoute(replacement, 0);
        expect(newGeneration, isNot(newModel));
        expect(captures.map((entry) => entry.$2), fixture.ids.values);
      },
    );
  });

  testWidgets(
    'public EVC bridge emits exact view-local activity and revokes queued listeners',
    (tester) => tester.runAsync(() async {
      await requireApprovalFor(_effectToolId);
      const library = 'package:execution_probe/main.dart';
      final compiler = Compiler()
        ..addPlugin(flutterEvalPlugin)
        ..addPlugin(const SessionExecutionDeclarations())
        ..entrypoints.add(library);
      final program = compiler.compile({
        'execution_probe': {
          'main.dart': '''
import 'package:adele_ui/session_execution_bridge.dart';
import 'package:flutter/widgets.dart';
int notifications = 0;
void changed() { notifications++; }
final void Function() listener = () => changed();
void subscribe() { subscribeSessionExecution(listener); }
void unsubscribe() { unsubscribeSessionExecution(listener); }
int count() => notifications;
String session() => currentSessionId();
Map<String, Object?> execution() => readSessionExecution();
Future<String> start() => startSessionRun();
Map<String, Object?> activity(String handle) => readSessionRunActivity(handle);
bool inspect(String handle) => inspectSessionActivity(handle);
Widget build(String handle) => buildSessionActivity(handle);
''',
        },
        'adele_ui': {
          'session_execution_bridge.dart': await File(
            '${Directory.current.parent.path}/packages/ui/lib/session_execution_bridge.dart',
          ).readAsString(),
        },
      });
      final controller = fixture.controller();
      var inspections = 0;
      var active = true;
      final source = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => active,
        inspect: (session, target) {
          expect(session, same(fixture.session));
          expect(target.sessionId, session.id);
          inspections++;
          return true;
        },
      );
      final bridge = SessionExecutionBridge(
        source: source,
        isActive: () => active,
      );
      final runtime = Runtime.ofProgram(program)
        ..addPlugin(flutterEvalPlugin)
        ..addPlugin(bridge);
      addTearDown(bridge.invalidate);
      Object? execute(String name) => runtime.executeLib(library, name);
      expect(
        copyStructuredBridgeData(execute('session')),
        fixture.session.id.value,
      );
      final initial = copyStructuredBridgeData(execute('execution'))! as Map;
      expect(initial['canStart'], isTrue);
      expect(initial, isNot(contains('messages')));
      execute('subscribe');
      execute('subscribe');
      final handle =
          (await (execute('start') as $Future).$value as $String).$value;
      final advancing = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      // Drain both asynchronous evidence invalidations before the capture frame.
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
      final runId = controller.currentRun!.run.id;
      final liveView = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => false,
      );
      addTearDown(liveView.invalidate);
      final liveHandle = liveView.openRunActivity(runId.value)!;
      expect(liveHandle, isNot(handle));
      expect(liveView.readRunActivity(liveHandle)['state'], 'running');
      expect(() => liveView.readRunActivity(handle), throwsStateError);
      final foreignSession = fixture.runtime.lifecycle.createSession(
        taskId: fixture.session.taskId,
        strategyId: fixture.session.strategyId,
      );
      final foreignController = SessionExecutionController(
        runtime: fixture.runtime,
        session: foreignSession,
      );
      addTearDown(foreignController.close);
      final foreignView = SessionExecutionPresentationSource(
        controller: foreignController,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => false,
      );
      addTearDown(foreignView.invalidate);
      expect(foreignView.openRunActivity(runId.value), isNull);
      call.propose(
        'view-owned',
        arguments: {
          'nested': [1, true, null],
        },
      );
      call.native();
      call.settle();
      await advancing;
      await tester.pumpAndSettle();
      final evidence =
          copyStructuredBridgeData(
                runtime.executeLib(library, 'activity', [$String(handle)]),
              )!
              as Map;
      final model = (evidence['models']! as List).single as Map;
      final outputs = model['outputs']! as List;
      expect(outputs.map((item) => (item as Map)['kind']), ['tool', 'native']);
      expect(evidence.toString(), isNot(contains('private-replay-data')));
      expect((outputs.last as Map)['compactText'], 'Safe native summary');
      final proposal = outputs.first as Map;
      expect(proposal['arguments'], {
        'nested': [1, true, null],
      });
      final tool = proposal['tool']! as Map;
      expect(tool['canonicalArguments'], proposal['arguments']);
      expect(tool['lifecycle'], 'approvalRequested');
      expect(tool['outcome'], isNull);
      expect((tool['effects']! as Map)['effects'], ['fileMutation']);
      expect(
        (tool['changes']! as List).map((change) => (change as Map)['kind']),
        ['prepared', 'policyEvaluated', 'approvalRequested'],
      );
      expect(
        () => (proposal['arguments']! as Map).clear(),
        throwsUnsupportedError,
      );
      final activity = (outputs.first as Map)['handle']! as String;
      expect(
        copyStructuredBridgeData(
          runtime.executeLib(library, 'inspect', [$String(activity)]),
        ),
        isTrue,
      );
      expect(inspections, 1);
      final built =
          (runtime.executeLib(library, 'build', [$String(activity)]) as $Value)
                  .$reified
              as Widget;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: built)));
      await tester.pumpAndSettle();
      expect(find.text('Tool: test_effect'), findsOneWidget);
      final retainedAction = tester
          .widget<TextButton>(find.byType(TextButton))
          .onPressed!;
      final otherView = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => throw StateError('Foreign view authority'),
      );
      expect(() => otherView.readRunActivity(handle), throwsStateError);
      expect(otherView.inspectActivity(activity), isFalse);
      final waitingHandle = otherView.openRunActivity(runId.value)!;
      expect(waitingHandle, isNot(handle));
      expect(waitingHandle, isNot(liveHandle));
      expect(otherView.readRunActivity(waitingHandle)['state'], 'waiting');
      expect(liveView.readRunActivity(liveHandle)['state'], 'waiting');
      expect(foreignView.openRunActivity(runId.value), isNull);
      expect(
        source.inspectActivity(controller.currentRun!.run.id.value),
        isFalse,
      );
      final repeated = source.readRunActivity(handle);
      expect(((repeated['models']! as List).single as Map)['outputs'], outputs);

      execute('unsubscribe');
      final before = copyStructuredBridgeData(execute('count'));
      controller.refresh();
      await tester.pumpAndSettle();
      expect(copyStructuredBridgeData(execute('count')), before);
      execute('subscribe');
      controller.refresh();
      active = false;
      bridge.invalidate();
      await tester.pumpAndSettle();
      expect(copyStructuredBridgeData(execute('count')), before);
      expect(
        copyStructuredBridgeData(
          runtime.executeLib(library, 'inspect', [$String(activity)]),
        ),
        isFalse,
      );
      expect(source.readExecution, throwsStateError);
      expect(() => source.readRunActivity(handle), throwsStateError);
      expect(source.buildActivity(activity), isA<SizedBox>());
      retainedAction();
      expect(inspections, 1);
      active = true;
      expect(source.readExecution, throwsStateError);
      expect(() => source.openRunActivity(runId.value), throwsStateError);
      retainedAction();
      expect(inspections, 1);
      expect(otherView.readRunActivity(waitingHandle)['state'], 'waiting');
      expect(controller.currentRun!.run.state, RunState.waiting);
      expect(fixture.tool.executions, 0);
      otherView.invalidate();
      await tester.pumpWidget(const SizedBox.shrink());
    }),
  );

  testWidgets(
    'common approval UI preserves proposal order and single-use decisions',
    (tester) => tester.runAsync(() async {
      await requireApprovalFor(_effectToolId);
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = fixture.controller();
      await tester.pumpWidget(
        MaterialApp(
          home: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Scaffold(
              body: SingleChildScrollView(
                child: RunExecutionStatus(
                  pendingApproval: controller.pendingApproval,
                  enabled: !controller.isAdvancing && !controller.isClosed,
                  isAdvancing: controller.isAdvancing,
                  failureMessage: controller.failureMessage,
                  unavailableReason: controller.unavailableReason,
                  onDecision: (approval, approved) =>
                      controller.resolveApproval(approval, approved: approved),
                ),
              ),
            ),
          ),
        ),
      );
      final firstId = await controller.startRun();
      final starting = controller.activeRunFuture!;
      await expectLater(controller.startRun(), throwsStateError);
      final call = await fixture.model.callAt(0);
      call.propose('first');
      call.propose('second');
      call.settle();
      await starting;
      await tester.pumpAndSettle();
      final run = controller.currentRun!.run;
      final first = controller.pendingApproval!;
      expect(run.id, firstId);
      expect(run.state, RunState.waiting);
      expect(fixture.tool.executions, 0);
      expect(fixture.model.calls, hasLength(1));
      expect(find.text('Modify files'), findsOneWidget);
      expect(find.textContaining('External access:'), findsNothing);
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Target (workspace): file:///source.dart'),
        findsOneWidget,
      );
      final allow = find.widgetWithText(FilledButton, 'Allow once');
      final retainedAllow = tester.widget<FilledButton>(allow).onPressed!;
      await tester.ensureVisible(allow);
      await tester.tap(find.widgetWithText(FilledButton, 'Allow once'));
      final allowing = controller.activeRunFuture!;
      expect(controller.resolveApproval(first, approved: true), isFalse);
      await allowing;
      await tester.pumpAndSettle();
      final second = controller.pendingApproval!;
      expect(second, isNot(same(first)));
      expect(second.canonicalArgumentsJson, first.canonicalArgumentsJson);
      expect(fixture.tool.executions, 1);
      expect(fixture.model.calls, hasLength(1));
      expect(controller.resolveApproval(first, approved: false), isFalse);
      retainedAllow();
      expect(controller.pendingApproval, same(second));
      expect(controller.activeRunFuture, isNull);
      await tester.ensureVisible(find.text('Deny'));
      await tester.tap(find.text('Deny'));
      final denying = controller.activeRunFuture!;
      final continuation = await fixture.model.callAt(1);
      expect(
        continuation.outcomes.map((item) => (item['callId'], item['status'])),
        [('first', 'success'), ('second', 'rejected')],
      );
      continuation.settle();
      await denying;
      await tester.pumpAndSettle();
      expect(controller.currentRun!.run, same(run));
      expect(run.state, RunState.completed);
      expect(controller.pendingApproval, isNull);
      expect(controller.failure, isNull);
      expect(fixture.tool.executions, 1);
      expect(_events(run).whereType<RunInterrupted>(), hasLength(2));
      expect(_events(run).whereType<ToolExecutionStarted>(), hasLength(1));
      final activity = controller.activityForRun(firstId)!;
      expect(activity.tools.map((item) => item.outcome!.disposition), [
        ToolOutcomeDisposition.success,
        ToolOutcomeDisposition.userRejected,
      ]);
      expect(
        () => controller.activitySnapshots.clear(),
        throwsUnsupportedError,
      );

      final secondId = await controller.startRun();
      final next = controller.activeRunFuture!;
      (await fixture.model.callAt(2)).settle();
      await next;
      expect(secondId, isNot(firstId));
      expect(controller.activityForRun(firstId), same(activity));
      expect(controller.activitySnapshots.map((item) => item.runId), [
        firstId,
        secondId,
      ]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
  );

  testWidgets(
    'external access is visible before Details despite a workspace-only summary',
    (tester) => tester.runAsync(() async {
      await requireApprovalFor(_effectToolId);
      fixture.tool
        ..effect = ToolEffect.fileRead
        ..summary = 'Read workspace files only.'
        ..targets.add(
          EffectTarget(
            uri: Uri.parse('file:///other%20file.dart'),
            scope: FileSystemScope.external,
          ),
        );
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('read');
      call.settle();
      await starting;
      final source = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => false,
      );
      addTearDown(source.invalidate);
      Widget status() => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: source.buildStatus()),
        ),
      );
      await tester.pumpWidget(status());
      final warning = find.text('External access: files outside the workspace');
      final allow = find.widgetWithText(FilledButton, 'Allow once');
      final deny = find.widgetWithText(OutlinedButton, 'Deny');
      expect(find.text('Read files'), findsOneWidget);
      expect(warning, findsOneWidget);
      expect(find.text(fixture.tool.summary), findsOneWidget);
      expect(find.textContaining('Target ('), findsNothing);
      expect(tester.widget<FilledButton>(allow).onPressed, isNotNull);
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Target (workspace): file:///source.dart\n'
          'Target (external): file:///other%20file.dart',
        ),
        findsOneWidget,
      );

      source.retainPresentation();
      await tester.pumpWidget(status());
      expect(warning, findsOneWidget);
      expect(tester.widget<FilledButton>(allow).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(deny).onPressed, isNull);
      expect(fixture.tool.executions, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
  );

  testWidgets(
    'progress capture coalesces per frame and a queued capture cannot publish after close',
    (tester) => tester.runAsync(() async {
      await requireApprovalFor(_effectToolId);
      var notifications = 0;
      var activityNotifications = 0;
      var ownerNotifications = 0;
      fixture.selectModel();
      final owners = fixture.owners()..addListener(() => ownerNotifications++);
      final controller = owners.getOrCreate(fixture.session)
        ..addListener(() => notifications++);
      controller.activityChanges.addListener(() => activityNotifications++);
      fixture.tool.gate = Completer<void>();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('progress');
      call.settle();
      await starting;
      expect(
        controller.resolveApproval(controller.pendingApproval!, approved: true),
        isTrue,
      );
      await fixture.tool.entered.future;
      await tester.pumpAndSettle();
      final run = controller.currentRun!.run;
      final before = controller.activitySnapshots.single;
      final tool = before.tools.single.id;
      final beforeNotifications = notifications;
      final beforeActivity = activityNotifications;
      final beforeOwners = ownerNotifications;
      expect(controller.sessionStateRevision, 1);
      for (var i = 0; i < 1000; i++) {
        run.record(
          ToolProgressObserved(
            invocationId: tool,
            progress: ToolProgress(content: 'chunk $i'),
          ),
        );
        await Future<void>.value();
      }
      expect(controller.activitySnapshots.single, same(before));
      expect(notifications, beforeNotifications);
      expect(activityNotifications, beforeActivity);
      await tester.pump();
      final captured = controller.activitySnapshots.single;
      expect(captured.sequence, before.sequence + 1000);
      expect(
        captured.tools.single.changes.where(
          (change) => change.kind == ToolActivityKind.progress,
        ),
        hasLength(1000),
      );
      expect(notifications, beforeNotifications + 1);
      expect(activityNotifications, beforeActivity + 1);
      expect(ownerNotifications, beforeOwners);
      expect(controller.sessionStateRevision, 1);
      expect(controller.activityForRun(run.id), same(captured));
      await tester.pump();
      expect(activityNotifications, beforeActivity + 1);
      run.record(
        ToolProgressObserved(
          invocationId: tool,
          progress: ToolProgress(content: 'late'),
        ),
      );
      await Future<void>.value();
      final closing = owners.close();
      fixture.tool.gate!.complete();
      (await fixture.model.callAt(1)).settle();
      await closing;
      await tester.pumpAndSettle();
      expect(controller.activitySnapshots.single, same(captured));
      expect(notifications, beforeNotifications + 1);
      expect(activityNotifications, beforeActivity + 1);
      expect(ownerNotifications, beforeOwners);
      expect(controller.sessionStateRevision, 1);
      expect(controller.activityForRun(run.id), isNull);
      expect(run.state, RunState.completed);
      expect(tester.takeException(), isNull);
    }),
  );

  test('activity retains tool semantics on stable output handles', () async {
    await requireApprovalFor(_effectToolId);
    fixture.tool.targets.add(
      EffectTarget(
        uri: fixture.tool.targets.single.uri,
        scope: FileSystemScope.external,
      ),
    );
    final controller = fixture.controller();
    final source = SessionExecutionPresentationSource(
      controller: controller,
      extensions: fixture.runtime.extensions,
      isActive: () => true,
      inspect: (_, _) => true,
    );
    addTearDown(source.invalidate);
    final handle = await source.startRun();
    final starting = controller.activeRunFuture!;
    final call = await fixture.model.callAt(0);
    final arguments = <String, Object?>{
      'nested': [1, true, null],
    };
    call.propose('unknown', alias: 'missing_tool', arguments: arguments);
    call.propose('first', arguments: arguments);
    call.propose('second', arguments: arguments);
    call.settle();
    await starting;

    List<Map<String, Object?>> outputs() {
      final activity = source.readRunActivity(handle);
      final model = (activity['models']! as List).first as Map;
      return (model['outputs']! as List).cast<Map<String, Object?>>();
    }

    final waiting = outputs();
    expect(waiting[0]['tool'], isNull);
    expect((waiting[0]['rejection']! as Map)['kind'], 'unknownAlias');
    expect((waiting[0]['rejection']! as Map)['message'], isNotEmpty);
    expect(waiting[0]['arguments'], arguments);
    final first = waiting[1]['tool']! as Map;
    expect(first['toolId'], 'dev.adele.test.effect');
    expect(first['canonicalArguments'], arguments);
    expect(first['lifecycle'], 'approvalRequested');
    expect(first['outcome'], isNull);
    final changes = (first['changes']! as List).cast<Map<String, Object?>>();
    expect(changes.map((change) => change['kind']), [
      'prepared',
      'policyEvaluated',
      'approvalRequested',
    ]);
    expect(changes[1]['policyDecision'], 'ask');
    expect((first['effects']! as Map)['effects'], ['fileMutation']);
    for (final observation in [first, changes[1], changes[2]]) {
      final targets = (observation['effects']! as Map)['targets']! as List;
      expect(targets, [
        {'uri': 'file:///source.dart', 'scope': 'workspace'},
        {'uri': 'file:///source.dart', 'scope': 'external'},
      ]);
      expect(
        () => (targets.last as Map)['scope'] = null,
        throwsUnsupportedError,
      );
    }
    expect(waiting[2]['tool'], isNull);
    expect(waiting[2]['rejection'], isNull);
    expect(() => first['lifecycle'] = 'completed', throwsUnsupportedError);
    expect(() => changes.first['kind'] = 'completed', throwsUnsupportedError);

    expect(
      controller.resolveApproval(controller.pendingApproval!, approved: true),
      isTrue,
    );
    await controller.activeRunFuture!;
    final advanced = outputs();
    expect(
      advanced.map((output) => output['handle']),
      waiting.map((output) => output['handle']),
    );
    final completed = advanced[1]['tool']! as Map;
    expect(completed['invocationId'], first['invocationId']);
    expect(completed['lifecycle'], 'completed');
    expect(completed['outcome'], {
      'disposition': 'success',
      'failureKind': null,
      'effectCertainty': 'knownOccurred',
      'modelContent': 'Executed fixture effect',
      'hostData': {
        'nested': [1, true, null],
      },
    });
    final completedChanges = (completed['changes']! as List)
        .cast<Map<String, Object?>>();
    expect(completedChanges.map((change) => change['kind']), [
      'prepared',
      'policyEvaluated',
      'approvalRequested',
      'approvalResolved',
      'executionStarted',
      'progress',
      'completed',
    ]);
    expect(completedChanges[3]['approved'], isTrue);
    expect(completedChanges[5]['progress'], {
      'kind': 'stdout',
      'content': 'fixture progress',
    });
    expect(completedChanges.last['outcome'], completed['outcome']);
    expect((advanced[2]['tool']! as Map)['lifecycle'], 'approvalRequested');
    expect(first['lifecycle'], 'approvalRequested');
    expect(first['outcome'], isNull);
    expect(waiting[2]['tool'], isNull);
    expect(advanced.toString(), isNot(contains('private diagnostic')));
    expect(
      () =>
          (((completed['outcome']! as Map)['hostData']! as Map)['nested']!
                  as List)
              .clear(),
      throwsUnsupportedError,
    );

    expect(
      controller.resolveApproval(controller.pendingApproval!, approved: false),
      isTrue,
    );
    final denying = controller.activeRunFuture!;
    (await fixture.model.callAt(1)).settle();
    await denying;
    final terminal = outputs();
    final rejected = terminal[2]['tool']! as Map;
    expect(rejected['lifecycle'], 'completed');
    expect((rejected['outcome']! as Map)['disposition'], 'userRejected');
    expect(
      (rejected['outcome']! as Map)['effectCertainty'],
      'knownNotOccurred',
    );
    expect(
      terminal.map((output) => output['handle']),
      waiting.map((output) => output['handle']),
    );
    expect(fixture.tool.executions, 1);
  });

  for (final authority in ['summary', 'target']) {
    test(
      'unsafe authority $authority cannot be allowed but can be denied',
      () async {
        await requireApprovalFor(_effectToolId);
        if (authority == 'summary') {
          fixture.tool.summary = 'Apply to file\u202E.dart';
        } else {
          fixture.tool.targets = [
            EffectTarget(
              uri: Uri.parse('adele-environment:/source/file%E2%80%AE.dart'),
              scope: FileSystemScope.external,
            ),
          ];
        }
        final controller = fixture.controller();
        await controller.startRun();
        final starting = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        call.propose('unsafe');
        call.settle();
        await starting;
        final approval = controller.pendingApproval!;
        expect(approval.hasUnsafeAuthorityText, isTrue);
        if (authority == 'summary') {
          expect(approval.summary, contains(r'\u202E'));
        } else {
          expect(approval.hasExternalTargets, isTrue);
          expect(approval.targetLabels.single, contains('file%E2%80%AE.dart'));
        }
        final journal = controller.currentRun!.run.journal.records;
        expect(controller.resolveApproval(approval, approved: true), isFalse);
        expect(controller.activeRunFuture, isNull);
        expect(controller.currentRun!.run.journal.records, journal);
        expect(fixture.tool.executions, 0);
        expect(controller.resolveApproval(approval, approved: false), isTrue);
        final resuming = controller.activeRunFuture!;
        final continuation = await fixture.model.callAt(1);
        expect(continuation.outcomes.single['status'], 'rejected');
        continuation.settle();
        await resuming;
        expect(fixture.tool.executions, 0);
        expect(controller.failure, isNull);
      },
    );
  }

  test(
    'approval keeps the exact retired tool and never executes its replacement',
    () async {
      await requireApprovalFor(_effectToolId);
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('retired');
      call.settle();
      await starting;
      await fixture.tools.close();
      final replacement = _Tool();
      fixture.tools = fixture.registerTool(replacement);
      expect(
        controller.resolveApproval(controller.pendingApproval!, approved: true),
        isTrue,
      );
      final resuming = controller.activeRunFuture!;
      final continuation = await fixture.model.callAt(1);
      expect(continuation.outcomes.single['status'], 'failed');
      continuation.settle();
      await resuming;
      expect(fixture.tool.executions, 0);
      expect(replacement.executions, 0);
      final result = _events(
        controller.currentRun!.run,
      ).whereType<ToolInvocationCompleted>().single.outcome;
      expect(result.failureKind, ToolFailureKind.staleBinding);
      expect(result.effectCertainty, EffectCertainty.knownNotOccurred);
    },
  );

  test(
    'activity observer failures cannot fail execution or skip settlement',
    () async {
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      final controller = SessionExecutionController(
        runtime: fixture.runtime,
        session: fixture.session,
        directModel: _fixtureModel,
        runIds: fixture.ids,
        onActivityChanged: () => throw StateError('Fixture observer failure'),
      );
      fixture.controllers.add(controller);
      await controller.startRun();
      final advancing = controller.activeRunFuture!;
      (await fixture.model.callAt(0)).settle();
      await advancing;
      expect(controller.currentRun!.run.state, RunState.completed);
      expect(controller.failure, isNull);
      expect(controller.activeRunFuture, isNull);
      expect(controller.activitySnapshots.single.state, RunState.completed);
      expect(errors, isNotEmpty);
      expect(
        errors.every(
          (error) =>
              error.exception.toString().contains('Fixture observer failure'),
        ),
        isTrue,
      );
    },
  );

  test(
    'checkpoint retirement does not invent a UI-owned Run failure',
    () async {
      final controller = fixture.controller();
      final id = await controller.startRun();
      final advancing = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      await fixture.runtime.lifecycle.close();
      call.native();
      await advancing;

      final run = controller.currentRun!.run;
      expect(controller.failure, isA<StateError>());
      expect(controller.isRunning, isFalse);
      expect(controller.isAdvancing, isFalse);
      expect(controller.pendingApproval, isNull);
      expect(run.state, RunState.running);
      expect(run.failure, isNull);
      expect(_events(run).whereType<RunFailed>(), isEmpty);
      expect(_events(run).whereType<ModelInvocationFailed>(), isEmpty);
      expect(fixture.runtime.store.runRecord(id), isNull);
      expect(fixture.runtime.lifecycle.runActivity(id), isNull);
      expect(fixture.tool.executions, 0);
      expect(fixture.executions.single.closeCalls, 1);
    },
  );

  test(
    'pinned strategy retirement rejects replacement and allocates no Run',
    () async {
      final controller = fixture.controller();
      await fixture.strategy.close();
      fixture.strategy = fixture.registerStrategy();
      expect(controller.canStart, isFalse);
      expect(controller.unavailableReason, contains('strategy'));
      await expectLater(controller.startRun(), throwsStateError);
      expect(fixture.ids.values, isEmpty);
      expect(fixture.executions, isEmpty);
      expect(fixture.model.calls, isEmpty);
    },
  );

  for (final foreign in [false, true]) {
    test(
      'expected strategy rejects ${foreign ? 'foreign' : 'retired'} same-ID bindings before Run allocation',
      () async {
        final controller = fixture.controller(pinStrategy: false);
        final expected = foreign
            ? OrchestrationStrategyResolver(
                ExtensionRegistry()..register(
                  point: orchestrationStrategyContributions,
                  id: fixture.runtime.extensions
                      .discover(orchestrationStrategyContributions)
                      .single
                      .id,
                  value: fixture.runtime.extensions
                      .discover(orchestrationStrategyContributions)
                      .single
                      .value,
                ),
              ).resolve(_strategyId)
            : fixture.runtime.lifecycle.resolveSessionStrategy(
                fixture.session.id,
              );
        final source = SessionExecutionPresentationSource(
          controller: controller,
          extensions: fixture.runtime.extensions,
          isActive: () => true,
          inspect: (_, _) => false,
          expectedStrategy: expected,
        );
        addTearDown(source.invalidate);
        if (!foreign) {
          await fixture.strategy.close();
          fixture.strategy = fixture.registerStrategy();
        }
        expect(controller.canStart, isTrue);
        await expectLater(
          source.startRun(),
          foreign ? throwsArgumentError : throwsA(isA<StaleExtensionBinding>()),
        );
        expect(controller.capturedStrategy, isNull);
        expect(fixture.ids.values, isEmpty);
        expect(fixture.model.calls, isEmpty);
        final fresh = fixture.runtime.lifecycle.resolveSessionStrategy(
          fixture.session.id,
        );
        await controller.startRun(expectedStrategy: fresh);
        expect(controller.strategy, isNull);
        expect(
          controller.capturedStrategy!.binding.isSameRegistration(
            fresh.binding,
          ),
          isTrue,
        );
        final advancing = controller.activeRunFuture!;
        (await fixture.model.callAt(0)).settle();
        await advancing;
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(fixture.ids.values, hasLength(1));
      },
    );
  }

  group('additive owning-backend services', () {
    late Directory installationRoot;
    late File hostArtifact;
    late String aotRuntime;
    late Program program;
    const library = 'package:affinity_probe/main.dart';
    const pluginId = 'dev.adele.test.affinity';

    setUpAll(() async {
      final artifacts = await Directory.systemTemp.createTemp(
        'adele-service-affinity-',
      );
      addTearDown(() => artifacts.delete(recursive: true));
      final dart =
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}';
      aotRuntime = File(dart).parent.uri
          .resolve(Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime')
          .toFilePath();
      hostArtifact = File('${artifacts.path}/host.aot');
      installationRoot = await Directory(
        '${artifacts.path}/installations',
      ).create();
      final installation = await Directory(
        '${installationRoot.path}/probe',
      ).create();
      final backendArtifact = File('${installation.path}/backend.aot');
      for (final target in [
        (
          entrypoint:
              'packages/plugin_backend_host/bin/adele_backend_host.dart',
          artifact: hostArtifact,
        ),
        (
          entrypoint: 'app/test/core/fixtures/remote_orchestration_probe.dart',
          artifact: backendArtifact,
        ),
      ]) {
        await compileAotSnapshot(
          dartExecutable: dart,
          workingDirectory: Directory.current.parent,
          entrypoint: target.entrypoint,
          artifact: target.artifact,
          stage: 'service-affinity',
        );
      }
      await File(
        '${installation.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': pluginId,
            'version': 'test',
            'displayName': 'Affinity probe',
          },
          'components': {
            'backend': {'artifact': 'backend.aot'},
          },
        }),
      );
      program =
          (Compiler()
                ..addPlugin(flutterEvalPlugin)
                ..addPlugin(const SessionExecutionDeclarations())
                ..addPlugin(const OwningBackendDeclarations())
                ..entrypoints.add(library))
              .compile({
                'affinity_probe': {
                  'main.dart': '''
import 'package:adele_ui/session_execution_bridge.dart';
import 'package:adele_ui/owning_backend_bridge.dart';
Map<String, Object?> read() => readSessionExecution();
Future<String> start() => startSessionRun();
Future<Object?> snapshot() => requestOwningBackend('probe', 'snapshot', <String, dynamic>{});
''',
                },
                'adele_ui': {
                  for (final name in [
                    'session_execution_bridge.dart',
                    'owning_backend_bridge.dart',
                  ])
                    name: await File('../packages/ui/lib/$name').readAsString(),
                },
                'adele_contract': {
                  'adele_contract.dart': evalContractSupportSource,
                },
              });
    });

    for (final attachDuringRun in [false, true]) {
      test(
        'independent first, owning attaches ${attachDuringRun ? 'during Run' : 'while idle'} and survives settlement',
        () async {
          await fixture.strategy.close();
          await fixture.runtime.plugins.start(
            installationRoot: installationRoot.path,
            dartaotruntimeExecutable: aotRuntime,
            hostArtifactPath: hostArtifact.path,
            startupArguments: {
              pluginId: [
                'dev.adele.test.execution.strategy',
                jsonEncode({'strategyId': _strategyId.value, 'hold': 'start'}),
              ],
            },
          );
          final installation =
              fixture.runtime.plugins.catalog!.installations.single;
          final backend = fixture.runtime.plugins.backendForInstallation(
            installation,
          )!;
          final strategy = fixture.runtime.lifecycle.resolveSessionStrategy(
            fixture.session.id,
          );
          expect(backend.strategyOrigin(strategy.binding), isNotNull);
          final channel = backend.openChannel(
            backendServices: ['probe'],
            strategyAffinity: PreparedStrategyAffinity.owningBackend,
            strategyBinding: strategy.binding,
            validatePresentation: () {},
          );
          addTearDown(
            () => channel.request('probe', 'release', {'operation': 'start'}),
          );
          SessionExecutionController? owner;
          var allocations = 0;
          final services = PreparedSessionServices(
            extensions: fixture.runtime.extensions,
            backends: fixture.runtime.plugins,
            controllerForSession: (session, pin) {
              expect(session, same(fixture.session));
              expect(pin, isNull);
              allocations++;
              return owner = fixture.controller(pinStrategy: false);
            },
            lookupControllerForSession: (_) => owner,
            inspectActivity: (_, _) => false,
            isCurrent: (session) => identical(session, fixture.session),
          );
          PreparedFrontendBridge bind(bool owning) {
            final descriptor = PreparedMainContentPresentation(
              extensionId: ExtensionId(
                'dev.adele.test.${owning ? 'owning' : 'independent'}',
              ),
              order: owning ? 100 : 0,
              library: library,
              initialize: 'initialize',
              entrypoint: 'build',
              sessionExecution: true,
              strategyAffinity: owning
                  ? PreparedStrategyAffinity.owningBackend
                  : PreparedStrategyAffinity.independent,
              backendServices: owning ? ['probe'] : [],
            );
            final contribution = MainContentContribution(
              order: descriptor.order,
              attach: (_) {},
            );
            final registration = fixture.runtime.extensions.register(
              point: mainContentContributions,
              id: descriptor.extensionId,
              value: contribution,
            );
            addTearDown(registration.close);
            services.registerMetadata(contribution, installation, descriptor);
            final bridge = services.bind(
              fixture.runtime.extensions
                  .discover(mainContentContributions)
                  .singleWhere((view) => view.id == descriptor.extensionId),
              session: fixture.session,
              isActive: () => true,
            );
            addTearDown(bridge.invalidate);
            return bridge;
          }

          bind(false);
          final controller = owner!;
          expect(controller.strategy, isNull);
          if (attachDuringRun) {
            await controller.startRun();
            await channel.request('probe', 'ready', {'operation': 'start'});
          }
          final bridge = bind(true);
          final eval = Runtime.ofProgram(program)
            ..addPlugin(flutterEvalPlugin)
            ..addPlugin(bridge);
          Map<String, Object?> read() =>
              copyStructuredBridgeData(eval.executeLib(library, 'read'))!
                  as Map<String, Object?>;
          Future<Object?> invoke(String name) async => copyStructuredBridgeData(
            await (eval.executeLib(library, name) as $Future).$value,
          );
          expect(allocations, 1);
          expect(owner, same(controller));
          expect(read()['running'], attachDuringRun);
          expect(await invoke('snapshot'), isA<Map<String, Object?>>());
          if (!attachDuringRun) {
            expect(await invoke('start'), isA<String>());
            await channel.request('probe', 'ready', {'operation': 'start'});
          }
          expect(read()['running'], isTrue);
          expect(
            controller.capturedStrategy!.binding.isSameRegistration(
              strategy.binding,
            ),
            isTrue,
          );
          final advancing = controller.activeRunFuture!;
          await channel.request('probe', 'release', {'operation': 'start'});
          (await fixture.model.callAt(0)).settle();
          (await fixture.model.callAt(1)).settle();
          await advancing;
          expect(controller.currentRun!.run.state, RunState.completed);
          expect(read()['canStart'], isTrue);
          expect(await invoke('snapshot'), isA<Map<String, Object?>>());
          expect(owner, same(controller));
          expect(controller.strategy, isNull);
          expect(allocations, 1);
          // The very same owning view can start another Run without pinning or
          // replacing the independent owner's ordinary strategy selection.
          await invoke('start');
          final second = controller.activeRunFuture!;
          (await fixture.model.callAt(2)).settle();
          (await fixture.model.callAt(3)).settle();
          await second;
          expect(read()['canStart'], isTrue);
          expect(controller.currentRun!.run.state, RunState.completed);
          expect(fixture.ids.values, hasLength(2));
          final snapshot = await invoke('snapshot') as Map<String, Object?>;
          expect(snapshot['executionCount'], 0);
          expect(
            (snapshot['records']! as List<Object?>)
                .where(
                  (record) =>
                      (record! as Map<String, Object?>)['operation'] ==
                      'materialize.begin',
                )
                .map(
                  (record) => (record! as Map<String, Object?>)['sessionId'],
                ),
            [fixture.session.id.value, fixture.session.id.value],
          );
        },
        timeout: const Timeout(Duration(minutes: 2)),
      );
    }
  });

  for (final contributed in [false, true]) {
    test(
      'accepted preparation retains the retired model; only a fresh Run binds replacement (contributed=$contributed)',
      () async {
        if (contributed) {
          final source = fixture.runtime.extensions.register(
            point: runModelPreferencesExtensionPoint,
            id: ExtensionId('dev.adele.test.preference.source'),
            value: RunModelPreferenceContribution(
              captureRun: (_, _) async => RunModelPreference(
                providerId: _providerId,
                modelId: 'selected',
              ),
            ),
          );
          addTearDown(source.close);
        }
        fixture.tool.materializeGate = Completer<void>();
        final controller = fixture.controller();
        await controller.startRun();
        final preparing = controller.activeRunFuture!;
        await fixture.tool.materializing.future;
        await fixture.modelRegistration.close();
        final replacement = _ModelChannel();
        fixture.modelRegistration = fixture.registerModel(replacement);
        fixture.tool.materializeGate!.complete();
        await preparing;
        expect(controller.failure, isNotNull);
        expect(controller.isRunning, isFalse);
        expect(fixture.model.calls, isEmpty);
        expect(replacement.calls, isEmpty);
        await controller.startRun();
        final retry = controller.activeRunFuture!;
        (await replacement.callAt(0)).settle();
        await retry;
        expect(controller.failure, isNull);
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(fixture.ids.values, hasLength(2));
      },
    );
  }

  test(
    'selected model retirement does not fall back to another provider',
    () async {
      final controller = fixture.controller();
      await fixture.modelRegistration.close();
      final other = _ModelChannel();
      fixture.modelRegistration = fixture.registerModel(
        other,
        providerId: ProviderId('dev.adele.test.other-model'),
      );
      expect(controller.canStart, isFalse);
      await expectLater(controller.startRun(), throwsStateError);
      expect(fixture.ids.values, isEmpty);
      expect(other.calls, isEmpty);
    },
  );

  for (final replaceWhileActive in [false, true]) {
    test(
      'unpinned affinity permits a fresh strategy only after settlement ($replaceWhileActive)',
      () async {
        final controller = fixture.controller(pinStrategy: false);
        final descriptor = PreparedMainContentPresentation(
          extensionId: ExtensionId('dev.adele.test.unpinned.presentation'),
          order: 100,
          library: 'package:independent/main.dart',
          initialize: 'initialize',
          entrypoint: 'buildView',
          sessionExecution: true,
        );
        final contribution = MainContentContribution(
          order: descriptor.order,
          attach: (_) {},
        );
        final presentation = fixture.runtime.extensions.register(
          point: mainContentContributions,
          id: descriptor.extensionId,
          value: contribution,
        );
        addTearDown(presentation.close);
        final services = PreparedSessionServices(
          extensions: fixture.runtime.extensions,
          backends: fixture.runtime.plugins,
          controllerForSession: (_, _) => controller,
          lookupControllerForSession: (_) => controller,
          inspectActivity: (_, _) => false,
          isCurrent: (session) => identical(session, fixture.session),
        );
        services.registerMetadata(
          contribution,
          PreparedPluginInstallation(
            metadata: PluginMetadata(
              id: PluginId('dev.adele.test.independent'),
              version: '0.1.0',
              displayName: 'Independent frontend',
            ),
            installationDirectory: Directory.systemTemp,
            backendArtifactUri: null,
          ),
          descriptor,
        );
        final view = fixture.runtime.extensions
            .discover(mainContentContributions)
            .single;
        void bind() {
          final bridge = services.bind(
            view,
            session: fixture.session,
            isActive: () => true,
          );
          addTearDown(bridge.invalidate);
        }

        bind();
        expect(controller.strategy, isNull);
        expect(fixture.ids.values, isEmpty);
        await controller.startRun();
        final first = controller.activeRunFuture!;
        final captured = controller.capturedStrategy!;
        final call = await fixture.model.callFor(fixture.session);
        if (!replaceWhileActive) {
          call.settle();
          await first;
        }
        await fixture.strategy.close();
        fixture.strategy = fixture.registerStrategy();
        final replacement = fixture.runtime.lifecycle.resolveSessionStrategy(
          fixture.session.id,
        );
        expect(captured.validateBinding, throwsA(isA<StaleExtensionBinding>()));
        expect(captured.binding.id, replacement.binding.id);
        expect(
          captured.binding.isSameRegistration(replacement.binding),
          isFalse,
        );
        if (replaceWhileActive) {
          expect(bind, throwsA(isA<StaleExtensionBinding>()));
          expect(controller.capturedStrategy, same(captured));
          expect(fixture.ids.values, hasLength(1));
          call.settle();
          await first;
        }
        expect(bind, returnsNormally);
        expect(controller.strategy, isNull);
        expect(controller.canStart, isTrue);
        await controller.startRun();
        expect(
          controller.capturedStrategy!.binding.isSameRegistration(
            replacement.binding,
          ),
          isTrue,
        );
        final second = controller.activeRunFuture!;
        (await fixture.model.callFor(fixture.session, 1)).settle();
        await second;
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(fixture.ids.values, hasLength(2));
      },
    );
  }

  test(
    'Allow once does not authorize the same arguments in a later model turn',
    () async {
      await requireApprovalFor(_effectToolId);
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final first = await fixture.model.callAt(0);
      first.propose('first-turn');
      first.settle();
      await starting;
      final original = controller.pendingApproval!;
      expect(controller.resolveApproval(original, approved: true), isTrue);
      final allowing = controller.activeRunFuture!;
      final second = await fixture.model.callAt(1);
      second.propose('second-turn');
      second.settle();
      await allowing;
      final repeated = controller.pendingApproval!;
      expect(repeated.canonicalArgumentsJson, original.canonicalArgumentsJson);
      expect(repeated, isNot(same(original)));
      expect(controller.resolveApproval(original, approved: true), isFalse);
      expect(fixture.tool.executions, 1);
      expect(controller.resolveApproval(repeated, approved: false), isTrue);
      final denying = controller.activeRunFuture!;
      final finalTurn = await fixture.model.callAt(2);
      expect(
        finalTurn.outcomes.map((item) => (item['callId'], item['status'])),
        [('first-turn', 'success'), ('second-turn', 'rejected')],
      );
      finalTurn.settle();
      await denying;
      expect(fixture.tool.executions, 1);
      expect(
        _events(controller.currentRun!.run).whereType<RunInterrupted>(),
        hasLength(2),
      );
    },
  );

  group('public tool authorization', () {
    setUp(() => fixture.runtime.plugins.start(installationRoot: ''));

    for (final decision in [
      ToolAuthorizationDecision.allow,
      ToolAuthorizationDecision.abstain,
    ]) {
      for (final denied in [false, true]) {
        test(
          '${decision.name} cannot weaken contributed ${denied ? 'deny' : 'ask'}',
          () async {
            registerPolicy('restriction', (request) {
              if (request.toolId != _effectToolId) {
                return ToolAuthorizationDecision.abstain;
              }
              return denied
                  ? ToolAuthorizationDecision.deny
                  : ToolAuthorizationDecision.ask;
            });
            var evaluations = 0;
            registerPolicy('opinion', (_) {
              evaluations++;
              return decision;
            });
            final controller = fixture.controller();
            await controller.startRun();
            var advancing = controller.activeRunFuture!;
            final call = await fixture.model.callAt(0);
            call.propose('restricted');
            call.settle();
            if (!denied) {
              await advancing;
              expect(controller.currentRun!.run.state, RunState.waiting);
              expect(fixture.tool.executions, 0);
              expect(
                controller.resolveApproval(
                  controller.pendingApproval!,
                  approved: true,
                ),
                isTrue,
              );
              advancing = controller.activeRunFuture!;
            }
            final continuation = await fixture.model.callAt(1);
            expect(
              continuation.outcomes.single['status'],
              denied ? 'rejected' : 'success',
            );
            continuation.settle();
            await advancing;
            final events = _events(controller.currentRun!.run);
            expect(
              events.whereType<ToolPolicyEvaluated>().single.decision,
              denied ? ToolPolicyDecision.deny : ToolPolicyDecision.ask,
            );
            expect(events.whereType<ToolPolicyFailed>(), isEmpty);
            expect(controller.pendingApproval, isNull);
            expect(fixture.tool.executions, denied ? 0 : 1);
            expect(evaluations, 1);
            expect(controller.failure, isNull);
          },
        );
      }
    }

    test(
      'deny restricts real reads and patches without executing either',
      () async {
        final filesystem = const FilesystemToolsPlugin().activate(
          fixture.runtime.extensions,
        );
        addTearDown(filesystem.close);
        final requests = <ToolAuthorizationRequest>[];
        registerPolicy('deny', (request) {
          requests.add(request);
          return ToolAuthorizationDecision.deny;
        });
        final controller = fixture.controller();
        await controller.startRun();
        final advancing = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        call.propose(
          'read',
          alias: 'read_file',
          arguments: {'relativePath': _EnvironmentChannel.sourcePath},
        );
        call.propose(
          'patch',
          alias: 'apply_patch',
          arguments: {
            'relativePath': _EnvironmentChannel.sourcePath,
            'expectedRevision': fixture.environment.revision,
            'edits': [
              {'search': 'before', 'replace': 'after'},
            ],
          },
        );
        call.settle();
        final continuation = await fixture.model.callAt(1);
        expect(
          continuation.outcomes.map((item) => (item['callId'], item['status'])),
          [('read', 'rejected'), ('patch', 'rejected')],
        );
        continuation.settle();
        await advancing;
        expect(requests.map((request) => request.toolId), [
          ToolId('dev.adele.plugin.filesystem-tools.read-file'),
          applyPatchToolId,
        ]);
        final events = _events(controller.currentRun!.run);
        expect(events.whereType<RunInterrupted>(), isEmpty);
        expect(events.whereType<ToolExecutionStarted>(), isEmpty);
        expect(events.whereType<ToolInvocationCompleted>(), hasLength(2));
        for (final result in events.whereType<ToolInvocationCompleted>()) {
          expect(
            result.outcome.disposition,
            ToolOutcomeDisposition.policyDenied,
          );
          expect(
            result.outcome.effectCertainty,
            EffectCertainty.knownNotOccurred,
          );
        }
        expect(fixture.environment.reads, isEmpty);
        expect(fixture.environment.writes, isEmpty);
        expect(fixture.environment.text, _EnvironmentChannel.initialText);
        expect(controller.pendingApproval, isNull);
        expect(controller.failure, isNull);
      },
    );

    test(
      'ask gates normalized reads with exact single-use approvals',
      () async {
        final filesystem = const FilesystemToolsPlugin().activate(
          fixture.runtime.extensions,
        );
        addTearDown(filesystem.close);
        final requests = <ToolAuthorizationRequest>[];
        registerPolicy('ask', (request) {
          requests.add(request);
          return ToolAuthorizationDecision.ask;
        });
        final controller = fixture.controller();
        final runId = await controller.startRun();
        final advancing = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        for (final callId in ['first', 'second']) {
          call.propose(
            callId,
            alias: 'read_file',
            arguments: {'relativePath': './lib//example.dart'},
          );
        }
        call.settle();
        await advancing;
        final run = controller.currentRun!.run;
        final first = controller.pendingApproval!;
        final request = requests.single;
        final prepared = _events(
          run,
        ).whereType<ToolInvocationPrepared>().single;
        final policy = _events(run).whereType<ToolPolicyEvaluated>().single;
        expect(run.state, RunState.waiting);
        expect(fixture.environment.reads, isEmpty);
        expect(
          request.toolId,
          ToolId('dev.adele.plugin.filesystem-tools.read-file'),
        );
        expect(request.runId, runId);
        expect(request.sessionId, fixture.session.id);
        expect(
          request.projectId,
          fixture.runtime.store.task(fixture.session.taskId)!.projectId,
        );
        expect(request.toolInvocationId, prepared.invocation.id);
        expect(request.canonicalArguments, {
          'relativePath': _EnvironmentChannel.sourcePath,
        });
        expect(
          request.canonicalArguments,
          prepared.invocation.canonicalArguments,
        );
        expect(
          jsonDecode(first.canonicalArgumentsJson),
          request.canonicalArguments,
        );
        expect(request.effects, same(policy.effects));
        expect(request.effects.effects, {ToolEffect.fileRead});
        expect(request.effects.uncertainty, EffectUncertainty.none);
        expect(first.targets.single.scope, FileSystemScope.workspace);
        expect(
          request.effects.targets.single.uri.path,
          endsWith('/${_EnvironmentChannel.sourcePath}'),
        );
        expect(
          () => request.canonicalArguments.clear(),
          throwsUnsupportedError,
        );
        final copied = PendingToolApproval(
          _events(run).whereType<RunInterrupted>().single.interruption
              as ToolApprovalInterruption,
        );
        expect(controller.resolveApproval(copied, approved: true), isFalse);
        expect(controller.pendingApproval, same(first));
        expect(controller.resolveApproval(first, approved: true), isTrue);
        expect(controller.resolveApproval(first, approved: true), isFalse);
        await controller.activeRunFuture!;
        final second = controller.pendingApproval!;
        expect(second, isNot(same(first)));
        expect(second.canonicalArgumentsJson, first.canonicalArgumentsJson);
        expect(requests, hasLength(2));
        expect(requests[1].toolInvocationId, isNot(request.toolInvocationId));
        expect(requests[1].canonicalArguments, request.canonicalArguments);
        expect(fixture.environment.reads, hasLength(1));
        expect(controller.resolveApproval(first, approved: true), isFalse);
        expect(controller.resolveApproval(second, approved: false), isTrue);
        final resuming = controller.activeRunFuture!;
        final continuation = await fixture.model.callAt(1);
        expect(
          continuation.outcomes.map((item) => (item['callId'], item['status'])),
          [('first', 'success'), ('second', 'rejected')],
        );
        continuation.settle();
        await resuming;
        expect(requests, hasLength(2));
        expect(fixture.environment.reads, hasLength(1));
        expect(_events(run).whereType<ToolExecutionStarted>(), hasLength(1));
        expect(_events(run).whereType<RunInterrupted>(), hasLength(2));
        expect(controller.failure, isNull);
      },
    );

    for (final asynchronous in [false, true]) {
      test(
        '${asynchronous ? 'asynchronous' : 'synchronous'} failure is infrastructure even after deny',
        () async {
          final filesystem = const FilesystemToolsPlugin().activate(
            fixture.runtime.extensions,
          );
          addTearDown(filesystem.close);
          final entered = Completer<ToolAuthorizationRequest>();
          final decision = Completer<ToolAuthorizationDecision>();
          addTearDown(() {
            if (!decision.isCompleted) {
              decision.complete(ToolAuthorizationDecision.allow);
            }
          });
          final failure = StateError('private policy failure');
          registerPolicy('a-deny', (_) => ToolAuthorizationDecision.deny);
          registerPolicy('b-failure', (request) {
            entered.complete(request);
            if (!asynchronous) throw failure;
            return decision.future;
          });
          final controller = fixture.controller();
          final runId = await controller.startRun();
          final advancing = controller.activeRunFuture!;
          final call = await fixture.model.callAt(0);
          call.propose(
            'read',
            alias: 'read_file',
            arguments: {'relativePath': _EnvironmentChannel.sourcePath},
          );
          call.settle();
          final request = await entered.future;
          if (asynchronous) {
            expect(controller.pendingApproval, isNull);
            expect(fixture.environment.reads, isEmpty);
            expect(
              _events(
                controller.currentRun!.run,
              ).whereType<ToolPolicyEvaluated>(),
              isEmpty,
            );
            decision.completeError(failure);
          }
          final continuation = await fixture.model.callAt(1);
          expect(continuation.outcomes.single['status'], 'failed');
          continuation.settle();
          await advancing;
          final events = _events(controller.currentRun!.run);
          final failed = events.whereType<ToolPolicyFailed>().single;
          expect(failed.invocationId, request.toolInvocationId);
          expect(failed.effects, same(request.effects));
          final outcome = events
              .whereType<ToolInvocationCompleted>()
              .single
              .outcome;
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, ToolFailureKind.infrastructure);
          expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
          expect(events.whereType<ToolPolicyEvaluated>(), isEmpty);
          expect(events.whereType<RunInterrupted>(), isEmpty);
          expect(events.whereType<ToolExecutionStarted>(), isEmpty);
          expect(fixture.environment.reads, isEmpty);
          expect(fixture.environment.writes, isEmpty);
          final activity = controller.activityForRun(runId)!.tools.single;
          expect(activity.changes.map((change) => change.kind), [
            ToolActivityKind.prepared,
            ToolActivityKind.policyFailed,
            ToolActivityKind.completed,
          ]);
          expect(activity.outcome!.failureKind, ToolFailureKind.infrastructure);
          expect(
            activity.outcome!.effectCertainty,
            EffectCertainty.knownNotOccurred,
          );
          expect(controller.pendingApproval, isNull);
          expect(controller.failure, isNull);
        },
      );
    }

    for (final retirement in [
      'before callback',
      'during callback',
      'after callback',
    ]) {
      test('retirement $retirement fails the captured evaluation', () async {
        final entered = Completer<void>();
        final decision = Completer<ToolAuthorizationDecision>();
        addTearDown(() {
          if (!decision.isCompleted) {
            decision.complete(ToolAuthorizationDecision.allow);
          }
        });
        var firstCalls = 0;
        var secondCalls = 0;
        var replacementCalls = 0;
        final first = registerPolicy('a-captured', (_) {
          firstCalls++;
          if (retirement == 'after callback') {
            return ToolAuthorizationDecision.deny;
          }
          entered.complete();
          return decision.future;
        });
        final second = registerPolicy('b-captured', (_) {
          secondCalls++;
          if (retirement != 'after callback') {
            return ToolAuthorizationDecision.allow;
          }
          entered.complete();
          return decision.future;
        });
        final controller = fixture.controller();
        final runId = await controller.startRun();
        final advancing = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        call.propose('retired-policy');
        call.settle();
        await entered.future;
        expect(fixture.tool.executions, 0);
        expect(controller.pendingApproval, isNull);
        final retireSecond = retirement == 'before callback';
        await (retireSecond ? second : first).close();
        registerPolicy(retireSecond ? 'b-captured' : 'a-captured', (_) {
          replacementCalls++;
          return ToolAuthorizationDecision.allow;
        });
        decision.complete(ToolAuthorizationDecision.allow);
        final continuation = await fixture.model.callAt(1);
        expect(continuation.outcomes.single['status'], 'failed');
        continuation.settle();
        await advancing;
        final events = _events(controller.currentRun!.run);
        expect(events.whereType<ToolPolicyFailed>(), hasLength(1));
        expect(events.whereType<ToolPolicyEvaluated>(), isEmpty);
        expect(events.whereType<ToolExecutionStarted>(), isEmpty);
        expect(events.whereType<RunInterrupted>(), isEmpty);
        final outcome = events
            .whereType<ToolInvocationCompleted>()
            .single
            .outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.failureKind, ToolFailureKind.infrastructure);
        expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
        expect(
          controller
              .activityForRun(runId)!
              .tools
              .single
              .changes
              .map((change) => change.kind),
          contains(ToolActivityKind.policyFailed),
        );
        expect(firstCalls, 1);
        expect(secondCalls, retirement == 'after callback' ? 1 : 0);
        expect(replacementCalls, 0);
        expect(fixture.tool.executions, 0);
        expect(controller.pendingApproval, isNull);
        expect(controller.failure, isNull);
      });
    }

    test(
      'registrations added during evaluation affect only the next request',
      () async {
        final filesystem = const FilesystemToolsPlugin().activate(
          fixture.runtime.extensions,
        );
        addTearDown(filesystem.close);
        final entered = Completer<void>();
        final decision = Completer<ToolAuthorizationDecision>();
        addTearDown(() {
          if (!decision.isCompleted) {
            decision.complete(ToolAuthorizationDecision.allow);
          }
        });
        var capturedCalls = 0;
        var addedCalls = 0;
        registerPolicy('a-captured', (_) {
          capturedCalls++;
          if (!entered.isCompleted) entered.complete();
          return decision.future;
        });
        final controller = fixture.controller();
        await controller.startRun();
        final advancing = controller.activeRunFuture!;
        final first = await fixture.model.callAt(0);
        first.propose(
          'first',
          alias: 'read_file',
          arguments: {'relativePath': _EnvironmentChannel.sourcePath},
        );
        first.settle();
        await entered.future;
        registerPolicy('b-added', (_) {
          addedCalls++;
          return ToolAuthorizationDecision.deny;
        });
        decision.complete(ToolAuthorizationDecision.allow);
        final second = await fixture.model.callAt(1);
        expect(second.outcomes.single['status'], 'success');
        expect(addedCalls, 0);
        second.propose(
          'second',
          alias: 'read_file',
          arguments: {'relativePath': _EnvironmentChannel.sourcePath},
        );
        second.settle();
        final continuation = await fixture.model.callAt(2);
        expect(
          continuation.outcomes.map((item) => (item['callId'], item['status'])),
          [('first', 'success'), ('second', 'rejected')],
        );
        continuation.settle();
        await advancing;
        expect(capturedCalls, 2);
        expect(addedCalls, 1);
        expect(fixture.environment.reads, hasLength(1));
        expect(controller.failure, isNull);
      },
    );

    for (final replace in [false, true]) {
      test(
        'completed ask survives ${replace ? 'replacement' : 'retirement'} during approval without reevaluation',
        () async {
          final filesystem = const FilesystemToolsPlugin().activate(
            fixture.runtime.extensions,
          );
          addTearDown(filesystem.close);
          var originalCalls = 0;
          var replacementCalls = 0;
          final original = registerPolicy('opinion', (_) {
            originalCalls++;
            return ToolAuthorizationDecision.ask;
          });
          final controller = fixture.controller();
          await controller.startRun();
          final advancing = controller.activeRunFuture!;
          final first = await fixture.model.callAt(0);
          first.propose(
            'first',
            alias: 'read_file',
            arguments: {'relativePath': _EnvironmentChannel.sourcePath},
          );
          first.settle();
          await advancing;
          final approval = controller.pendingApproval!;
          expect(fixture.environment.reads, isEmpty);
          await original.close();
          if (replace) {
            registerPolicy('opinion', (_) {
              replacementCalls++;
              return ToolAuthorizationDecision.deny;
            });
          }
          expect(controller.resolveApproval(approval, approved: true), isTrue);
          final resuming = controller.activeRunFuture!;
          final second = await fixture.model.callAt(1);
          expect(second.outcomes.single['status'], 'success');
          expect(originalCalls, 1);
          expect(replacementCalls, 0);
          expect(fixture.environment.reads, hasLength(1));
          expect(controller.resolveApproval(approval, approved: true), isFalse);
          second.propose(
            'second',
            alias: 'read_file',
            arguments: {'relativePath': _EnvironmentChannel.sourcePath},
          );
          second.settle();
          final continuation = await fixture.model.callAt(2);
          expect(
            continuation.outcomes.map(
              (item) => (item['callId'], item['status']),
            ),
            [
              ('first', 'success'),
              ('second', replace ? 'rejected' : 'success'),
            ],
          );
          continuation.settle();
          await resuming;
          final events = _events(controller.currentRun!.run);
          expect(events.whereType<ToolPolicyFailed>(), isEmpty);
          expect(events.whereType<RunInterrupted>(), hasLength(1));
          expect(
            events.whereType<ToolPolicyEvaluated>().map(
              (event) => event.decision,
            ),
            [
              ToolPolicyDecision.ask,
              replace ? ToolPolicyDecision.deny : ToolPolicyDecision.allow,
            ],
          );
          final prepared = events.whereType<ToolInvocationPrepared>().toList();
          expect(prepared[1].invocation.id, isNot(prepared[0].invocation.id));
          expect(originalCalls, 1);
          expect(replacementCalls, replace ? 1 : 0);
          expect(fixture.environment.reads, hasLength(replace ? 1 : 2));
          expect(controller.pendingApproval, isNull);
          expect(controller.failure, isNull);
        },
      );
    }
  });

  for (final failure in ['revision changed', 'Environment retired']) {
    test(
      'approval cannot override $failure while a real patch is pending',
      () async {
        await requireApprovalFor(applyPatchToolId);
        final filesystem = const FilesystemToolsPlugin().activate(
          fixture.runtime.extensions,
        );
        addTearDown(filesystem.close);
        final controller = fixture.controller();
        await controller.startRun();
        final starting = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        final arguments = <String, Object?>{
          'relativePath': _EnvironmentChannel.sourcePath,
          'expectedRevision': fixture.environment.revision,
          'edits': [
            {'search': 'before', 'replace': 'after'},
          ],
        };
        call.propose(
          'guarded-patch',
          alias: 'apply_patch',
          arguments: arguments,
        );
        call.settle();
        await starting;
        final approval = controller.pendingApproval!;
        expect(jsonDecode(approval.canonicalArgumentsJson), arguments);
        final replacement = _EnvironmentChannel();
        if (failure == 'revision changed') {
          fixture.environment.text =
              '// External change\n${fixture.environment.text}';
          fixture.environment.revision = 'external-revision';
        } else {
          await fixture.environmentRegistration.close();
          fixture.environmentRegistration = fixture.registerEnvironment(
            replacement,
          );
        }
        final before = fixture.environment.text;
        expect(controller.resolveApproval(approval, approved: true), isTrue);
        final resuming = controller.activeRunFuture!;
        final continuation = await fixture.model.callAt(1);
        expect(continuation.outcomes.single['status'], 'failed');
        final events = _events(controller.currentRun!.run);
        final result = failure == 'revision changed'
            ? events.whereType<ToolExecutionCompleted>().single.outcome
            : events.whereType<ToolInvocationCompleted>().single.outcome;
        expect(
          result.failureKind,
          failure == 'revision changed'
              ? ToolFailureKind.domain
              : ToolFailureKind.staleBinding,
        );
        expect(result.effectCertainty, EffectCertainty.knownNotOccurred);
        if (failure == 'revision changed') {
          expect(result.hostData['code'], environmentRevisionConflictCode);
        } else {
          expect(
            _events(
              controller.currentRun!.run,
            ).whereType<ToolExecutionStarted>(),
            isEmpty,
          );
        }
        expect(fixture.environment.writes, isEmpty);
        expect(fixture.environment.text, before);
        expect(replacement.reads, isEmpty);
        expect(replacement.writes, isEmpty);
        continuation.settle();
        await resuming;
        expect(controller.currentRun!.run.state, RunState.completed);
        expect(controller.failure, isNull);
      },
    );
  }

  test(
    'safe tool identity permits exact control-bearing patch payload',
    () async {
      await requireApprovalFor(applyPatchToolId);
      final filesystem = const FilesystemToolsPlugin().activate(
        fixture.runtime.extensions,
      );
      addTearDown(filesystem.close);
      const replacement =
          'line one\nline two\r\n\t\u0000\u0085\u202E\u200D\u{E0020}';
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      final arguments = <String, Object?>{
        'relativePath': _EnvironmentChannel.sourcePath,
        'expectedRevision': fixture.environment.revision,
        'edits': [
          {'search': 'before', 'replace': replacement},
        ],
      };
      call.propose('payload', alias: 'apply_patch', arguments: arguments);
      call.settle();
      await starting;
      final approval = controller.pendingApproval!;
      expect(approval.hasUnsafeAuthorityText, isFalse);
      expect(jsonDecode(approval.canonicalArgumentsJson), arguments);
      expect(approval.canonicalArgumentsJson, contains(r'\u202E'));
      expect(controller.resolveApproval(approval, approved: true), isTrue);
      final resuming = controller.activeRunFuture!;
      final continuation = await fixture.model.callAt(1);
      expect(continuation.outcomes.single['status'], 'success');
      expect(
        fixture.environment.writes.single['replacementText'],
        _EnvironmentChannel.initialText.replaceFirst('before', replacement),
      );
      continuation.settle();
      await resuming;
      expect(controller.failure, isNull);
    },
  );

  test(
    'model failure settles and allows a fresh Run without strategy history',
    () async {
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      (await fixture.model.callAt(0)).settle(fails: true);
      await starting;
      expect(controller.currentRun!.run.state, RunState.failed);
      expect(
        controller.failureMessage,
        'Run failed: model rateLimited.\n'
        'Last failed model invocation: rateLimited (provider code: 429).\n'
        'Fixture failure',
      );
      expect(controller.canStart, isTrue);
      final failed = controller.currentRun!.run.id;
      expect(
        fixture.runtime.store.runRecord(failed)!.state,
        RunTerminalState.failed,
      );
      await controller.startRun();
      expect(controller.failureMessage, isNull);
      final retry = controller.activeRunFuture!;
      final next = await fixture.model.callAt(1);
      expect(next.request['input'], isEmpty);
      next.settle();
      await retry;
      expect(controller.currentRun!.run.id, isNot(failed));
      expect(controller.currentRun!.run.state, RunState.completed);
      expect(controller.failure, isNull);
      expect(
        fixture.runtime.store
            .runsForSession(fixture.session.id)
            .map((record) => record.state),
        unorderedEquals([RunTerminalState.failed, RunTerminalState.completed]),
      );
    },
  );

  testWidgets(
    'remote Run failure presents its own model evidence without private data',
    (tester) => tester.runAsync(() async {
      fixture.gatesFor(fixture.session).onStart = (host) async {
        host.start();
        final turn = await host.invokeModel(
          StrategyInferenceMaterial(input: []),
        );
        final remote = RemoteStrategyModelTurn.fromLocal(
          turn,
          toolSnapshotHandle: 'fixture-snapshot',
          proposalHandle: (_) => throw StateError('No proposals expected.'),
        ).toLocal(tools: turn.tools);
        host.fail(
          RemoteOrchestrationFailure.fromLocal(remote.failure!).toLocal(),
        );
      };
      final controller = fixture.controller();
      final source = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => false,
      );
      addTearDown(source.invalidate);
      final runId = await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.native();
      call.settle(
        fails: true,
        failure: {
          'kind': 'unavailable',
          'providerCode': 'service_busy',
          'providerMessage': 'The model service is temporarily unavailable.',
          'providerDetails': {'private': 'private-provider-details'},
        },
      );
      await starting;
      expect(controller.failure, isA<RemoteStrategyFailure>());
      final activity = controller.activityForRun(runId)!;
      expect(activity.failure!.kind, 'unknown');
      expect(activity.models.single.failure!.kind, 'unavailable');
      const message =
          'Run failed. Check strategy, model and Task Environment availability.\n'
          'Last failed model invocation: unavailable (provider code: service_busy).\n'
          'The model service is temporarily unavailable.';
      expect(controller.failureMessage, message);
      expect(source.readExecution()['failure'], message);
      expect(
        controller.failureMessage,
        isNot(contains('private-provider-details')),
      );
      expect(controller.failureMessage, isNot(contains('private-replay-data')));
      expect(
        controller.failureMessage,
        isNot(contains('RemoteStrategyFailure')),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RunExecutionStatus(
              pendingApproval: null,
              enabled: true,
              isAdvancing: false,
              failureMessage: controller.failureMessage,
              unavailableReason: null,
              onDecision: (_, _) => fail('No approval expected.'),
            ),
          ),
        ),
      );
      expect(find.text(message), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
  );

  test(
    'host limit survives an outer error; a new Run clears the status',
    () async {
      final gates = fixture.gatesFor(fixture.session);
      gates.onStart = (host) async {
        host.start();
        try {
          for (var i = 0; i < 5; i++) {
            await host.invokeModel(StrategyInferenceMaterial(input: []));
          }
        } on Object {
          throw StateError('Outer advancement failure');
        }
      };
      final controller = fixture.controller();
      final failed = await controller.startRun();
      final running = controller.activeRunFuture!;
      for (var i = 0; i < 4; i++) {
        (await fixture.model.callAt(i)).settle();
      }
      await running;
      const summary =
          'Model invocation limit reached. This Run stopped after '
          'reaching its limit of 4 model invocations.';
      expect(controller.failure, isA<ModelInvocationLimitReached>());
      expect(
        controller.failureMessage,
        '$summary\n\n'
        'You can start another Run in this Session. If you are working with '
        'a conversational agent, send a message such as "Continue" to ask '
        'it to carry on.\n\n'
        'If this happens frequently, increase Maximum Model Invocations per '
        'Run under Global Settings → Agents → Execution, then restart ADELE.',
      );
      final retained = controller.retainedActivityForRun(failed)!;
      expect(retained.failure!.message, summary);
      expect(retained.failure!.kind, 'modelInvocationLimit');
      expect(retained.models, hasLength(4));
      expect(fixture.model.calls, hasLength(4));

      gates.onStart = null;
      final next = await controller.startRun();
      expect(next, isNot(failed));
      expect(controller.failureMessage, isNull);
      final finishing = controller.activeRunFuture!;
      (await fixture.model.callAt(4)).settle();
      await finishing;
      expect(controller.stateForRun(next), RunState.completed);
      expect(controller.stateForRun(failed), RunState.failed);
      expect(controller.failureMessage, isNull);
    },
  );

  test(
    'a remote strategy failure code cannot impersonate the host limit',
    () async {
      fixture.gatesFor(fixture.session).onStart = (host) async {
        host.start();
        host.fail(
          RemoteOrchestrationFailure(
            code: 'modelInvocationLimit',
            message: 'Model invocation limit reached.',
          ).toLocal(),
        );
      };
      final controller = fixture.controller();
      final runId = await controller.startRun();
      await controller.activeRunFuture;
      expect(controller.activityForRun(runId)!.failure!.kind, 'unknown');
      expect(
        controller.failureMessage,
        'Run failed. Check strategy, model and Task Environment availability.',
      );
    },
  );

  test(
    'missing startup limit refuses admission before model dispatch',
    () async {
      final unconfigured = await _Fixture.create(maxModelInvocations: null);
      addTearDown(unconfigured.close);
      final controller = unconfigured.controller();
      expect(controller.canStart, isFalse);
      expect(
        controller.unavailableReason,
        ModelInvocationLimitUnavailable.message,
      );
      await expectLater(controller.startRun(), throwsStateError);
      expect(unconfigured.executions, isEmpty);
      expect(unconfigured.model.calls, isEmpty);
    },
  );

  for (final failedRun in [true, false]) {
    test(
      'last failed model is context only for a failed Run (failed=$failedRun)',
      () async {
        fixture.gatesFor(fixture.session).onStart = (host) async {
          host.start();
          for (var index = 0; index < 3; index++) {
            await host.invokeModel(StrategyInferenceMaterial(input: []));
          }
          // A strategy may recover from model failures, then fail independently.
          if (!failedRun) host.complete();
          throw StateError('private-unrelated-strategy-error');
        };
        final controller = fixture.controller();
        final runId = await controller.startRun();
        final starting = controller.activeRunFuture!;
        (await fixture.model.callAt(0)).settle(fails: true);
        (await fixture.model.callAt(1)).settle(
          fails: true,
          failure: {
            'kind': 'capacity',
            'providerCode': 'model_busy',
            'providerMessage': 'The requested model is busy.',
            'providerDetails': <String, Object?>{},
          },
        );
        (await fixture.model.callAt(2)).settle();
        await starting;
        final activity = controller.activityForRun(runId)!;
        expect(
          activity.state,
          failedRun ? RunState.failed : RunState.completed,
        );
        expect(activity.models, hasLength(3));
        expect(activity.models.last.failure, isNull);
        const generic =
            'Run failed. Check strategy, model and Task Environment availability.';
        expect(
          controller.failureMessage,
          failedRun
              ? '$generic\n'
                    'Last failed model invocation: capacity (provider code: model_busy).\n'
                    'The requested model is busy.'
              : generic,
        );
        expect(controller.failureMessage, isNot(contains('rateLimited')));
        expect(controller.failureMessage, isNot(contains('private-unrelated')));
      },
    );
  }

  for (final typedFailure in [true, false]) {
    test(
      'missing safe model details use public fallback (typed=$typedFailure)',
      () async {
        final controller = fixture.controller();
        await controller.startRun();
        final starting = controller.activeRunFuture!;
        final call = await fixture.model.callAt(0);
        if (typedFailure) {
          call.settle(
            fails: true,
            failure: {
              'kind': 'transport',
              'providerCode': null,
              'providerMessage': null,
              'providerDetails': {'private': 'private-provider-details'},
            },
          );
        } else {
          call.events.addError(StateError('private-transport-error'));
        }
        await starting;
        expect(
          controller.failureMessage,
          endsWith(
            'Last failed model invocation: ${typedFailure ? 'transport' : 'unknown'}.\n'
            'Model invocation failed.',
          ),
        );
        expect(controller.failureMessage, isNot(contains('provider code:')));
        expect(controller.failureMessage, isNot(contains('private-')));
      },
    );
  }

  test('model failure details never cross Run or Session boundaries', () async {
    final controller = fixture.controller();
    final first = await controller.startRun();
    final starting = controller.activeRunFuture!;
    (await fixture.model.callAt(0)).settle(fails: true);
    await starting;
    expect(controller.failureMessage, contains('Fixture failure'));

    final foreign = fixture.controller(session: fixture.anotherSession());
    await foreign.startRun();
    final foreignStarting = foreign.activeRunFuture!;
    (await fixture.model.callAt(1)).settle(
      fails: true,
      failure: {
        'kind': 'permission',
        'providerCode': 'foreign_session_code',
        'providerMessage': 'Foreign Session failure.',
        'providerDetails': <String, Object?>{},
      },
    );
    await foreignStarting;
    expect(foreign.failureMessage, contains('Foreign Session failure.'));
    expect(controller.failureMessage, isNot(contains('foreign_session_code')));

    fixture.gatesFor(fixture.session).startError = StateError('private-start');
    final second = await controller.startRun();
    expect(controller.failureMessage, isNull);
    await controller.activeRunFuture;
    expect(controller.stateForRun(second), RunState.failed);
    expect(controller.activityForRun(second)!.models, isEmpty);
    expect(controller.activityForRun(first)!.models.single.failure, isNotNull);
    expect(
      controller.failureMessage,
      'Run failed. Check strategy, model and Task Environment availability.',
    );
    expect(fixture.model.calls, hasLength(2));
  });

  test(
    'failure before host start remains failed after reentry and retry',
    () async {
      final failure = StateError('Backend failed before starting');
      final gates = fixture.gatesFor(fixture.session)..startError = failure;
      final controller = fixture.controller();
      final runId = await controller.startRun();
      await controller.activeRunFuture;
      expect(controller.failure, same(failure));
      expect(controller.stateForRun(runId), RunState.failed);
      expect(controller.currentRun!.run.state, RunState.created);
      expect(fixture.runtime.store.runRecord(runId), isNull);
      expect(fixture.executions.single.closeCalls, 1);
      final reopened = SessionExecutionPresentationSource(
        controller: controller,
        extensions: fixture.runtime.extensions,
        isActive: () => true,
        inspect: (_, _) => false,
      );
      addTearDown(reopened.invalidate);
      final handle = reopened.openRunActivity(runId.value)!;
      expect(reopened.readRunActivity(handle)['state'], 'failed');
      expect(reopened.readRunActivity(handle)['models'], isEmpty);
      gates.startError = null;
      await controller.startRun();
      final retry = controller.activeRunFuture!;
      (await fixture.model.callFor(fixture.session)).settle();
      await retry;
      expect(controller.failure, isNull);
      expect(reopened.readRunActivity(handle)['state'], 'failed');
      expect(fixture.runtime.store.runRecord(runId), isNull);
      expect(controller.currentRun!.run.state, RunState.completed);
    },
  );

  test(
    'a registered provider alone does not select a model for a Session',
    () async {
      final controller = fixture.owners().getOrCreate(fixture.session);
      expect(controller.canStart, isFalse);
      expect(controller.unavailableReason, contains('Select a Model Preset'));
      await expectLater(controller.startRun(), throwsStateError);
      expect(fixture.ids.values, isEmpty);
      expect(controller.latestRunId, isNull);
      expect(controller.sessionStateRevision, 0);
      expect(fixture.materializing.isCompleted, isFalse);
      expect(fixture.model.calls, isEmpty);
      expect(
        fixture.runtime.lifecycle.hasSessionExecution(fixture.session),
        isFalse,
      );
    },
  );

  test(
    'close abandons waiting approval without resolution or notifications',
    () async {
      await requireApprovalFor(_effectToolId);
      var notifications = 0;
      final controller = fixture.controller(onChanged: () => notifications++);
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('abandoned');
      call.settle();
      await starting;
      final run = controller.currentRun!.run;
      final approval = controller.pendingApproval!;
      final journal = run.journal.records;
      final evidence = controller.activitySnapshots;
      final beforeClose = notifications;
      final closing = controller.close();
      expect(controller.close(), same(closing));
      expect(controller.resolveApproval(approval, approved: true), isFalse);
      expect(controller.resolveApproval(approval, approved: false), isFalse);
      await expectLater(controller.startRun(), throwsStateError);
      await closing;
      expect(run.state, RunState.waiting);
      final interruption =
          run.interruptions.values.single as ToolApprovalInterruption;
      await expectLater(
        controller.currentRun!.resolveApproval(
          ToolApprovalResolution(
            interruptionId: interruption.id,
            toolInvocationId: interruption.toolInvocationId,
            approved: true,
          ),
        ),
        throwsA(isA<InvalidRunOperation>()),
      );
      expect(run.journal.records, journal);
      expect(controller.activitySnapshots, evidence);
      expect(controller.activityForRun(run.id), isNull);
      expect(notifications, beforeClose);
      expect(fixture.tool.executions, 0);
      expect(fixture.executions.single.closeCalls, 1);
      expect(fixture.runtime.store.runRecord(run.id), isNull);
    },
  );

  test(
    'close drains accepted effects and model settlement without late UI updates',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.tool.gate = Completer<void>();
      var notifications = 0;
      final controller = fixture.controller(onChanged: () => notifications++);
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('draining');
      call.settle();
      await starting;
      expect(
        controller.resolveApproval(controller.pendingApproval!, approved: true),
        isTrue,
      );
      final active = controller.activeRunFuture!;
      await fixture.tool.entered.future;
      final beforeClose = notifications;
      final evidence = controller.activitySnapshots;
      var closed = false;
      final closing = controller.close();
      final observed = closing.then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      fixture.tool.gate!.complete();
      final continuation = await fixture.model.callAt(1);
      expect(closed, isFalse);
      continuation.settle();
      await active;
      await observed;
      expect(controller.currentRun!.run.state, RunState.completed);
      expect(controller.activitySnapshots, evidence);
      expect(notifications, beforeClose);
      expect(fixture.tool.executions, 1);
      expect(fixture.executions.single.closeCalls, 1);
    },
  );

  test(
    'close drains late materialization and releases the execution once',
    () async {
      fixture.materialization = Completer<void>();
      fixture.executionCloseGate = Completer<void>();
      var notifications = 0;
      final controller = fixture.controller(onChanged: () => notifications++);
      await controller.startRun();
      final active = controller.activeRunFuture!;
      await fixture.materializing.future;
      final beforeClose = notifications;
      final closing = controller.close();
      expect(controller.close(), same(closing));
      expect(controller.currentRun, isNull);
      fixture.materialization!.complete();
      (await fixture.model.callAt(0)).settle();
      await fixture.executions.single.closing.future;
      var closed = false;
      final observed = closing.then((_) => closed = true);
      await Future<void>.delayed(Duration.zero);
      expect(closed, isFalse);
      expect(fixture.executions.single.closeCalls, 1);
      fixture.executionCloseGate!.complete();
      await active;
      await observed;
      expect(fixture.executions.single.closeCalls, 1);
      expect(controller.currentRun, isNull);
      expect(controller.activitySnapshots, isEmpty);
      expect(notifications, beforeClose);
    },
  );

  test(
    'close drains an accepted effect only to the next approval, without resolving it',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.tool.gate = Completer<void>();
      final controller = fixture.controller();
      await controller.startRun();
      final starting = controller.activeRunFuture!;
      final call = await fixture.model.callAt(0);
      call.propose('accepted');
      call.propose('late-pending');
      call.settle();
      await starting;
      final first = controller.pendingApproval!;
      expect(controller.resolveApproval(first, approved: true), isTrue);
      await fixture.tool.entered.future;
      final evidence = controller.activitySnapshots;
      final closing = controller.close();
      fixture.tool.gate!.complete();
      await closing;
      final run = controller.currentRun!.run;
      expect(run.state, RunState.waiting);
      expect(
        (run.interruptions.values.single as ToolApprovalInterruption)
            .invocation
            .proposal
            .providerCallId,
        'late-pending',
      );
      expect(_events(run).whereType<RunInterruptionResolved>(), hasLength(1));
      expect(_events(run).whereType<ToolExecutionStarted>(), hasLength(1));
      expect(controller.activitySnapshots, evidence);
      expect(controller.pendingApproval, same(first));
      expect(controller.resolveApproval(first, approved: true), isFalse);
      expect(fixture.tool.executions, 1);
      expect(fixture.model.calls, hasLength(1));
    },
  );

  for (final preparation in ['scheduled', 'tools', 'strategy']) {
    test(
      'application exit deadline fences late $preparation preparation',
      () async {
        final gate = Completer<void>();
        if (preparation == 'tools') fixture.tool.materializeGate = gate;
        if (preparation == 'strategy') fixture.materialization = gate;
        fixture.selectModel();
        final owners = fixture.owners();
        final controller = owners.getOrCreate(fixture.session);
        expect(owners.hasActiveWork, isFalse);
        final accepted = controller.startRun();
        final active = controller.activeRunFuture!;
        expect(owners.hasActiveWork, isTrue);
        if (preparation == 'tools') await fixture.tool.materializing.future;
        if (preparation == 'strategy') await fixture.materializing.future;
        final closing = owners.close();
        owners.interruptForApplicationExit();
        owners.interruptForApplicationExit();
        await fixture.runtime.close();
        gate.complete();
        await accepted;
        await active;
        await closing;
        expect(owners.close(), same(closing));
        expect(owners.hasActiveWork, isFalse);
        expect(controller.currentRun, isNull);
        expect(controller.failure, isNull);
        expect(controller.activitySnapshots, isEmpty);
        expect(fixture.model.calls, isEmpty);
        expect(fixture.tool.executions, 0);
        expect(
          fixture.runtime.store.runRecord(controller.latestRunId!),
          isNull,
        );
        expect(
          fixture.executions,
          hasLength(preparation == 'strategy' ? 1 : 0),
        );
        if (fixture.executions.isNotEmpty) {
          expect(fixture.executions.single.host.state, RunState.created);
          expect(fixture.executions.single.closeCalls, 1);
        }
      },
    );
  }

  test(
    'application exit deadline fences every retained owner despite hanging provider cancellation',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.selectModel();
      final owners = fixture.owners();
      owners.getOrCreate(fixture.session); // An idle presented Session.
      final waiting = owners.getOrCreate(fixture.anotherSession());
      final streaming = owners.getOrCreate(fixture.anotherSession());
      expect(owners.hasActiveWork, isFalse);
      await waiting.startRun();
      final preparing = waiting.activeRunFuture!;
      final waitingCall = await fixture.model.callFor(waiting.session);
      waitingCall.propose('unresolved');
      waitingCall.settle();
      await preparing;
      expect(waiting.isAdvancing, isFalse);
      expect(owners.hasActiveWork, isTrue);
      final approval = waiting.pendingApproval!;
      final waitingRun = waiting.currentRun!.run;
      final waitingEvidence = waitingRun.journal.records;

      await streaming.startRun();
      final active = streaming.activeRunFuture!;
      final call = await fixture.model.callFor(streaming.session);
      final cancellation = Completer<void>();
      var cancellations = 0;
      call.events.onCancel = () {
        cancellations++;
        return cancellation.future;
      };
      final streamingRun = streaming.currentRun!.run;
      final streamingEvidence = streamingRun.journal.records;
      final closing = owners.close();
      owners.interruptForApplicationExit();
      expect(cancellations, 1);
      owners.interruptForApplicationExit();
      expect(() => owners.getOrCreate(fixture.session), throwsStateError);
      expect(waiting.resolveApproval(approval, approved: false), isFalse);
      expect(waiting.resolveApproval(approval, approved: true), isFalse);
      await fixture.runtime.close();
      await active.timeout(const Duration(seconds: 1));
      await closing.timeout(const Duration(seconds: 1));
      expect(cancellation.isCompleted, isFalse);
      expect(owners.hasActiveWork, isFalse);
      call.propose('too-late');
      call.settle();
      cancellation.completeError(StateError('late cancellation failure'));
      await Future<void>.delayed(Duration.zero);
      expect(cancellations, 1);
      expect(streamingRun.state, RunState.running);
      expect(waitingRun.state, RunState.waiting);
      expect(waitingRun.journal.records, waitingEvidence);
      expect(streamingRun.journal.records, streamingEvidence);
      expect(fixture.runtime.store.runRecord(waitingRun.id), isNull);
      expect(fixture.runtime.store.runRecord(streamingRun.id), isNull);
      expect(fixture.tool.executions, 0);
      expect(fixture.model.calls, hasLength(2));
      expect(fixture.executions.map((execution) => execution.closeCalls), [
        1,
        1,
      ]);
    },
  );

  test(
    'owner lookup is passive and rejects equivalent noncanonical Sessions',
    () async {
      final owners = fixture.owners();
      final other = fixture.anotherSession();
      var notifications = 0;
      owners.addListener(() => notifications++);
      for (final session in [fixture.session, other]) {
        expect(owners.lookup(session), isNull);
        expect(owners.statusFor(session), 'idle');
      }
      owners.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(owners.length, 0);
      expect(notifications, 0);
      expect(fixture.ids.values, isEmpty);
      expect(fixture.executions, isEmpty);
      expect(fixture.model.calls, isEmpty);

      final equivalent = Session(
        id: fixture.session.id,
        taskId: fixture.session.taskId,
        strategyId: fixture.session.strategyId,
      );
      expect(() => owners.lookup(equivalent), throwsArgumentError);
      expect(() => owners.statusFor(equivalent), throwsArgumentError);
      expect(() => owners.getOrCreate(equivalent), throwsArgumentError);
      expect(owners.length, 0);

      final strategy = fixture.runtime.lifecycle.resolveSessionStrategy(
        fixture.session.id,
      );
      final first = owners.getOrCreate(fixture.session, strategy: strategy);
      expect(first.capturedStrategy, same(strategy));
      expect(owners.getOrCreate(fixture.session), same(first));
      final second = owners.getOrCreate(other);
      expect(second, isNot(same(first)));
      expect(owners.length, 2);
      expect(first.latestRunId, isNull);
      expect(first.sessionStateRevision, 0);
      expect(fixture.executions, isEmpty);
      expect(fixture.ids.values, isEmpty);
      owners.refresh();
      owners.refresh();
      expect(notifications, 0);
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      owners.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      final closing = owners.close();
      expect(owners.isClosed, isTrue);
      expect(first.isClosed, isTrue);
      expect(second.isClosed, isTrue);
      expect(owners.close(), same(closing));
      expect(() => owners.getOrCreate(fixture.session), throwsStateError);
      expect(
        () => owners.getOrCreate(fixture.anotherSession()),
        throwsStateError,
      );
      await closing;
      expect(notifications, 1);
    },
  );

  test('owners forward explicit Run IDs with a contributed model', () async {
    final ids = _RunIds();
    fixture.selectModel();
    final owners = fixture.owners(runIds: ids);
    final first = owners.getOrCreate(fixture.session);
    final second = owners.getOrCreate(fixture.anotherSession());
    await first.startRun();
    final startingA = first.activeRunFuture!;
    await second.startRun();
    final startingB = second.activeRunFuture!;
    (await fixture.model.callFor(second.session)).settle();
    await startingB;
    (await fixture.model.callFor(first.session)).settle();
    await startingA;
    expect(ids.values, [RunId('execution-1'), RunId('execution-2')]);
    expect(fixture.ids.values, isEmpty);
  });

  test(
    'two owners progress independently through preparation, approval and settlement',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.selectModel();
      final owners = fixture.owners();
      final a = fixture.session;
      final b = fixture.anotherSession();
      final gatesA = fixture.gatesFor(a)..materialization = Completer<void>();
      final gatesB = fixture.gatesFor(b)..closeGate = Completer<void>();
      final effectGate = Completer<void>();
      fixture.tool.sessionGates[a.id] = effectGate;
      final first = owners.getOrCreate(a);
      final second = owners.getOrCreate(b);
      final acceptedA = first.startRun();
      final activeA = first.activeRunFuture!;
      expect(first.latestRunId, RunId('execution-1'));
      expect(first.sessionStateRevision, 0);
      expect(owners.statusFor(a), 'preparing');
      expect(owners.getOrCreate(a), same(first));
      final runA = await acceptedA;
      await gatesA.materializing.future;

      final runB = await second.startRun();
      final activeB = second.activeRunFuture!;
      expect(runB, RunId('execution-2'));
      expect(runB, isNot(runA));
      final callB = await fixture.model.callFor(b);
      expect(owners.statusFor(a), 'preparing');
      expect(owners.statusFor(b), 'running');
      expect(second.sessionStateRevision, 1);
      expect(owners.getOrCreate(b), same(second));
      callB.propose('same-provider-call');
      callB.settle();
      await activeB;
      expect(owners.statusFor(b), 'waitingForApproval');
      expect(second.sessionStateRevision, 1);
      expect(gatesA.materialization!.isCompleted, isFalse);

      gatesA.materialization!.complete();
      final callA = await fixture.model.callFor(a);
      callA.propose('same-provider-call');
      callA.settle();
      await activeA;
      expect(owners.statusFor(a), 'waitingForApproval');
      expect(first.sessionStateRevision, 1);
      final approvalA = first.pendingApproval!;
      final approvalB = second.pendingApproval!;
      expect(
        approvalA.canonicalArgumentsJson,
        approvalB.canonicalArgumentsJson,
      );
      expect(first.resolveApproval(approvalB, approved: true), isFalse);
      expect(second.resolveApproval(approvalA, approved: false), isFalse);
      expect(owners.getOrCreate(a), same(first));
      expect(owners.getOrCreate(b), same(second));
      expect(first.resolveApproval(approvalA, approved: true), isTrue);
      final effectA = first.activeRunFuture!;
      await fixture.tool.enteredFor(a);
      expect(owners.statusFor(a), 'running');
      expect(owners.statusFor(b), 'waitingForApproval');
      expect(second.pendingApproval, same(approvalB));
      expect(fixture.tool.executedSessions, [a.id]);

      expect(second.resolveApproval(approvalB, approved: false), isTrue);
      final finishB = second.activeRunFuture!;
      final continuationB = await fixture.model.callFor(b, 1);
      expect(continuationB.outcomes.single['status'], 'rejected');
      continuationB.settle();
      final executionB = fixture.executions.singleWhere(
        (execution) => execution.host.sessionId == b.id,
      );
      await executionB.closing.future;
      expect(second.currentRun!.run.state, RunState.completed);
      expect(second.isAdvancing, isTrue);
      expect(second.canStart, isFalse);
      expect(second.sessionStateRevision, 1);
      expect(owners.statusFor(b), 'running');
      expect(owners.getOrCreate(b), same(second));
      await expectLater(second.startRun(), throwsStateError);
      expect(fixture.ids.values, [runA, runB]);
      expect(effectGate.isCompleted, isFalse);
      gatesB.closeGate!.complete();
      await finishB;
      expect(second.sessionStateRevision, 2);
      expect(owners.statusFor(b), 'completed');
      expect(executionB.closeCalls, 1);
      expect(owners.statusFor(a), 'running');

      effectGate.complete();
      final continuationA = await fixture.model.callFor(a, 1);
      expect(continuationA.outcomes.single['status'], 'success');
      continuationA.settle();
      await effectA;
      expect(first.sessionStateRevision, 2);
      expect(first.latestRunId, runA);
      expect(second.latestRunId, runB);
      expect(owners.statusFor(a), 'completed');
      expect(first.activityForRun(runB), isNull);
      expect(second.activityForRun(runA), isNull);
      expect(first.resolveApproval(approvalA, approved: true), isFalse);
      expect(second.resolveApproval(approvalB, approved: false), isFalse);
      expect(
        first.activityForRun(runA)!.tools.single.outcome!.disposition,
        ToolOutcomeDisposition.success,
      );
      expect(
        second.activityForRun(runB)!.tools.single.outcome!.disposition,
        ToolOutcomeDisposition.userRejected,
      );
      expect(fixture.executions.map((execution) => execution.closeCalls), [
        1,
        1,
      ]);

      final next = await owners.getOrCreate(a).startRun();
      final restarting = first.activeRunFuture!;
      expect(next, RunId('execution-3'));
      expect(first.sessionStateRevision, 2);
      (await fixture.model.callFor(a, 2)).settle();
      await restarting;
      expect(first.sessionStateRevision, 4);
      expect(first.latestRunId, next);
      expect(first.activityForRun(runA)!.state, RunState.completed);
      expect(second.latestRunId, runB);
      await owners.close();
      expect(fixture.executions.map((execution) => execution.closeCalls), [
        1,
        1,
        1,
      ]);
    },
  );

  for (final retired in ['strategy', 'provider']) {
    test(
      'acceptance captures $retired synchronously before scheduled preparation',
      () async {
        final controller = fixture.controller(pinStrategy: false);
        final strategy = fixture.runtime.lifecycle.resolveSessionStrategy(
          fixture.session.id,
        );
        expect(controller.capturedStrategy, isNull);
        final accepted = controller.startRun();
        final advancing = controller.activeRunFuture!;
        expect(
          controller.capturedStrategy!.binding.isSameRegistration(
            strategy.binding,
          ),
          isTrue,
        );
        expect(controller.latestRunId, RunId('execution-1'));
        expect(controller.sessionStateRevision, 0);
        Future<void> retirement;
        if (retired == 'strategy') {
          retirement = fixture.strategy.close();
          fixture.strategy = fixture.registerStrategy();
        } else {
          retirement = fixture.modelRegistration.close();
          fixture.modelRegistration = fixture.registerModel(_ModelChannel());
        }
        await retirement;
        expect(await accepted, RunId('execution-1'));
        await advancing;
        expect(controller.failure, isNotNull);
        expect(controller.isRunning, isFalse);
        expect(
          controller.stateForRun(controller.latestRunId!),
          RunState.failed,
        );
        expect(controller.sessionStateRevision, retired == 'strategy' ? 1 : 2);
        expect(fixture.models.every((model) => model.calls.isEmpty), isTrue);
        expect(fixture.ids.values, [RunId('execution-1')]);
        expect(
          controller.capturedStrategy!.binding.isSameRegistration(
            strategy.binding,
          ),
          isTrue,
        );
      },
    );
  }

  test(
    'refresh observes provider retirement without replacing a waiting binding',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.selectModel();
      final owners = fixture.owners();
      final a = fixture.session;
      final b = fixture.anotherSession();
      final first = owners.getOrCreate(a);
      final second = owners.getOrCreate(b);
      final runId = await first.startRun();
      final starting = first.activeRunFuture!;
      final call = await fixture.model.callFor(a);
      call.propose('retained');
      call.settle();
      await starting;
      await Future<void>.delayed(Duration.zero);
      var notifications = 0;
      owners.addListener(() => notifications++);
      final approval = first.pendingApproval;
      final revision = first.sessionStateRevision;
      await fixture.modelRegistration.close();
      owners.refresh();
      owners.refresh();
      expect(notifications, 0);
      expect(first.unavailableReason, contains('provider'));
      // Unlike a waiting Run's exact binding, an idle Session's preference is
      // read only during preparation, not as a side effect of refresh.
      expect(second.unavailableReason, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      final replacement = _ModelChannel();
      fixture.modelRegistration = fixture.registerModel(replacement);
      owners.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1);
      expect(first.unavailableReason, contains('provider'));
      expect(second.unavailableReason, isNull);
      expect(first.pendingApproval, same(approval));
      expect(first.latestRunId, runId);
      expect(first.sessionStateRevision, revision);
      expect(owners.statusFor(a), 'waitingForApproval');
      expect(owners.statusFor(b), 'idle');
      expect(owners.length, 2);
      expect(replacement.calls, isEmpty);
      expect(fixture.ids.values, [runId]);
    },
  );

  test(
    'close fences all owners before draining and waits for siblings after cleanup failure',
    () async {
      await requireApprovalFor(_effectToolId);
      fixture.selectModel();
      final owners = fixture.owners();
      final a = fixture.session;
      final b = fixture.anotherSession();
      final failure = StateError('First owner cleanup failed');
      final gatesA = fixture.gatesFor(a)
        ..closeGate = Completer<void>()
        ..closeError = failure;
      final gatesB = fixture.gatesFor(b)..closeGate = Completer<void>();
      var ownerNotifications = 0;
      var controllerNotifications = 0;
      owners.addListener(() => ownerNotifications++);
      final first = owners.getOrCreate(a)
        ..addListener(() => controllerNotifications++);
      final second = owners.getOrCreate(b)
        ..addListener(() => controllerNotifications++);
      final runA = await first.startRun();
      final callA = await fixture.model.callFor(a);
      final runB = await second.startRun();
      final waitingB = second.activeRunFuture!;
      final callB = await fixture.model.callFor(b);
      callB.propose('abandoned');
      callB.settle();
      await waitingB;
      await Future<void>.delayed(Duration.zero);
      final approval = second.pendingApproval!;
      final journalB = second.currentRun!.run.journal.records;
      final beforeOwners = ownerNotifications;
      final beforeControllers = controllerNotifications;
      final revisions = [
        first.sessionStateRevision,
        second.sessionStateRevision,
      ];
      final closing = owners.close();
      expect(owners.close(), same(closing));
      expect(owners.isClosed, isTrue);
      expect(first.isClosed, isTrue);
      expect(second.isClosed, isTrue);
      expect(first.canStart, isFalse);
      expect(second.resolveApproval(approval, approved: true), isFalse);
      expect(second.resolveApproval(approval, approved: false), isFalse);
      expect(() => owners.getOrCreate(a), throwsStateError);
      var settled = false;
      final observed = closing.then<void>(
        (_) => fail('The cleanup failure must be retained'),
        onError: (Object error) {
          expect(error, same(failure));
          settled = true;
        },
      );
      final executionB = fixture.executions.singleWhere(
        (execution) => execution.host.sessionId == b.id,
      );
      // B begins release while A's model invocation still prevents A draining.
      await executionB.closing.future;
      expect(first.activeRunFuture, isNotNull);
      expect(executionB.closeCalls, 1);
      expect(settled, isFalse);
      callA.settle();
      final executionA = fixture.executions.singleWhere(
        (execution) => execution.host.sessionId == a.id,
      );
      await executionA.closing.future;
      gatesA.closeGate!.complete();
      await first.activeRunFuture;
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      expect(gatesB.closeGate!.isCompleted, isFalse);
      gatesB.closeGate!.complete();
      await observed;
      expect(settled, isTrue);
      expect(owners.close(), same(closing));
      await expectLater(owners.close(), throwsA(same(failure)));
      fixture.ownerCollections.remove(owners);
      owners.refresh();
      first.refresh();
      second.refresh();
      await Future<void>.delayed(Duration.zero);
      expect(ownerNotifications, beforeOwners);
      expect(controllerNotifications, beforeControllers);
      expect([
        first.sessionStateRevision,
        second.sessionStateRevision,
      ], revisions);
      expect(fixture.executions.map((execution) => execution.closeCalls), [
        1,
        1,
      ]);
      expect(second.currentRun!.run.state, RunState.waiting);
      expect(second.currentRun!.run.journal.records, journalB);
      expect(fixture.runtime.store.runRecord(runB), isNull);
      expect(
        fixture.runtime.store.runRecord(runA)!.state,
        RunTerminalState.completed,
      );
      expect(fixture.tool.executions, 0);
    },
  );

  test('failed terminal release fences only that retained owner', () async {
    fixture.selectModel();
    final owners = fixture.owners();
    final a = fixture.session;
    final b = fixture.anotherSession();
    final failure = StateError('Execution release failed');
    fixture.gatesFor(a).closeError = failure;
    final first = owners.getOrCreate(a);
    final runA = await first.startRun();
    final advancingA = first.activeRunFuture!;
    (await fixture.model.callFor(a)).settle();
    await advancingA;
    expect(first.failure, same(failure));
    expect(first.canStart, isFalse);
    expect(first.unavailableReason, contains('could not be released'));
    expect(owners.statusFor(a), 'failed');
    await expectLater(first.startRun(), throwsStateError);
    expect(fixture.ids.values, [runA]);
    final second = owners.getOrCreate(b);
    final runB = await second.startRun();
    final advancingB = second.activeRunFuture!;
    (await fixture.model.callFor(b)).settle();
    await advancingB;
    expect(second.canStart, isTrue);
    expect(owners.statusFor(b), 'completed');
    expect(
      fixture.runtime.store.runRecord(runB)!.state,
      RunTerminalState.completed,
    );
    await expectLater(owners.close(), throwsA(same(failure)));
    fixture.ownerCollections.remove(owners);
    expect(fixture.executions.map((execution) => execution.closeCalls), [1, 1]);
  });

  test('close suppresses an already queued owner notification', () async {
    final owners = fixture.owners();
    var notifications = 0;
    owners.addListener(() => notifications++);
    owners.getOrCreate(fixture.session);
    final closing = owners.close();
    await closing;
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 0);
    expect(fixture.ids.values, isEmpty);
  });

  for (final preparing in [true, false]) {
    for (final fails in [true, false]) {
      test(
        'close freezes presentation during ${preparing ? 'preparation' : 'streaming'} and drains ${fails ? 'failure' : 'success'}',
        () async {
          if (preparing) fixture.materialization = Completer<void>();
          var notifications = 0;
          final controller = fixture.controller(
            onChanged: () => notifications++,
          );
          await controller.startRun();
          final active = controller.activeRunFuture!;
          if (preparing) {
            await fixture.materializing.future;
          } else {
            await fixture.model.callAt(0);
          }
          final execution = controller.currentRun;
          final evidence = controller.activitySnapshots;
          final beforeClose = notifications;
          var closed = false;
          final closing = controller.close();
          final observed = closing.then((_) => closed = true);
          await expectLater(controller.startRun(), throwsStateError);
          fixture.materialization?.complete();
          final call = await fixture.model.callAt(0);
          expect(closed, isFalse);
          call.settle(fails: fails);
          await active;
          await observed;
          expect(controller.currentRun, same(execution));
          expect(controller.activitySnapshots, evidence);
          expect(notifications, beforeClose);
          expect(controller.failure, isNull);
          expect(controller.activeRunFuture, isNull);
          expect(
            fixture.executions.single.host.state,
            fails ? RunState.failed : RunState.completed,
          );
          expect(fixture.executions.single.closeCalls, 1);
        },
      );
    }
  }
}

final class _Fixture {
  _Fixture(this.maxModelInvocations);

  final int? maxModelInvocations;
  late final runtime = AdeleRuntime(
    maxModelInvocations: maxModelInvocations,
    ids: MonotonicProductIdSource(seed: 'execution'),
    runIds: ids,
  );
  final ids = _RunIds();
  final model = _ModelChannel();
  final models = <_ModelChannel>[];
  final environment = _EnvironmentChannel();
  final tool = _Tool();
  final executions = <_Execution>[];
  final expectedFeedback = <SessionFeedbackReceipt?>[];
  final controllers = <SessionExecutionController>[];
  final ownerCollections = <SessionExecutionOwners>[];
  final sessionGates = <SessionId, _SessionGates>{};
  final materializing = Completer<void>();
  Completer<void>? materialization;
  Completer<void>? executionCloseGate;
  late ExtensionRegistration strategy;
  late ExtensionRegistration tools;
  late CapabilityRegistration modelRegistration;
  late CapabilityRegistration environmentRegistration;
  late Session session;

  Session anotherSession() => runtime.lifecycle.createSession(
    taskId: session.taskId,
    strategyId: _strategyId,
  );

  _SessionGates gatesFor(Session session) =>
      sessionGates.putIfAbsent(session.id, _SessionGates.new);

  void selectModel() {
    final registration = runtime.extensions.register(
      point: runModelPreferencesExtensionPoint,
      id: ExtensionId('dev.adele.test.execution.preference'),
      value: RunModelPreferenceContribution(
        captureRun: (_, _) async => _fixtureModel,
      ),
    );
    addTearDown(registration.close);
  }

  SessionExecutionOwners owners({RunIdSource? runIds}) {
    final owners = SessionExecutionOwners(runtime: runtime, runIds: runIds);
    ownerCollections.add(owners);
    return owners;
  }

  static Future<_Fixture> create({int? maxModelInvocations = 4}) async {
    final fixture = _Fixture(maxModelInvocations);
    fixture.runtime.plugins.configureSettingsLoader(
      (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
    );
    fixture.strategy = fixture.registerStrategy();
    fixture.tools = fixture.registerTool(fixture.tool);
    fixture.modelRegistration = fixture.registerModel(fixture.model);
    fixture.environmentRegistration = fixture.registerEnvironment(
      fixture.environment,
    );
    final project = fixture.runtime.lifecycle.createProject(
      Uri.parse('file:///execution-test/'),
    );
    final created = await fixture.runtime.lifecycle.createTask(
      projectId: project.id,
      title: 'Generic execution',
    );
    fixture.session = fixture.runtime.lifecycle.createSession(
      taskId: created.task.id,
      strategyId: _strategyId,
    );
    return fixture;
  }

  CapabilityRegistration registerModel(
    _ModelChannel channel, {
    ProviderId? providerId,
    bool Function()? isAvailable,
  }) {
    models.add(channel);
    return runtime.registry.register(
      provider: ProviderDescriptor(
        id: providerId ?? _providerId,
        capability: modelProviderCapability,
        pluginId: 'dev.adele.test.model',
        displayName: 'Test model',
        serviceId: modelProviderServiceId,
      ),
      endpoint: AdeleRequestChannelEndpoint(
        channel: channel,
        serviceId: modelProviderServiceId,
        isAvailable: isAvailable ?? () => true,
      ),
    );
  }

  CapabilityRegistration registerEnvironment(_EnvironmentChannel channel) =>
      runtime.registry.register(
        provider: ProviderDescriptor(
          id: ProviderId('dev.adele.test.environment'),
          capability: environmentProviderCapability,
          pluginId: 'dev.adele.test.environment',
          displayName: 'Test environment',
          serviceId: environmentProviderServiceId,
        ),
        endpoint: AdeleRequestChannelEndpoint(
          channel: channel,
          serviceId: environmentProviderServiceId,
          isAvailable: () => true,
        ),
      );

  ExtensionRegistration registerStrategy() => runtime.extensions.register(
    point: orchestrationStrategyContributions,
    id: ExtensionId('dev.adele.test.execution.strategy'),
    value: OrchestrationStrategyContribution(
      strategyId: _strategyId,
      materialize: (context) async {
        expectedFeedback.add(context.expectedFeedback);
        if (!materializing.isCompleted) materializing.complete();
        final gates = gatesFor(context.session);
        if (!gates.materializing.isCompleted) gates.materializing.complete();
        await materialization?.future;
        await gates.materialization?.future;
        final execution = _Execution(
          context.host,
          gates.closeGate ?? executionCloseGate,
          closeError: gates.closeError,
          startError: gates.startError,
          onStart: gates.onStart,
        );
        executions.add(execution);
        return execution;
      },
    ),
  );

  ExtensionRegistration registerTool(_Tool tool) => runtime.extensions.register(
    point: modelToolContributions,
    id: ExtensionId('dev.adele.test.execution.tools'),
    value: tool,
  );

  SessionExecutionController controller({
    Session? session,
    bool pinStrategy = true,
    RunIdSource? runIds,
    VoidCallback? onChanged,
  }) {
    session ??= this.session;
    final controller = SessionExecutionController(
      runtime: runtime,
      session: session,
      strategy: pinStrategy
          ? runtime.lifecycle.resolveSessionStrategy(session.id)
          : null,
      directModel: _fixtureModel,
      runIds: runIds,
      onChanged: onChanged,
    );
    controllers.add(controller);
    return controller;
  }

  Future<void> close() async {
    if (materialization case final gate? when !gate.isCompleted) {
      gate.complete();
    }
    if (tool.gate case final gate? when !gate.isCompleted) gate.complete();
    if (tool.materializeGate case final gate? when !gate.isCompleted) {
      gate.complete();
    }
    if (executionCloseGate case final gate? when !gate.isCompleted) {
      gate.complete();
    }
    for (final gates in sessionGates.values) {
      if (gates.materialization case final gate? when !gate.isCompleted) {
        gate.complete();
      }
      if (gates.closeGate case final gate? when !gate.isCompleted) {
        gate.complete();
      }
    }
    for (final gate in tool.sessionGates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    for (final model in models) {
      model.close();
    }
    for (final controller in controllers) {
      await controller.close();
    }
    for (final owners in ownerCollections) {
      await owners.close();
    }
    await tools.close();
    await strategy.close();
    await modelRegistration.close();
    await environmentRegistration.close();
    await runtime.close();
  }
}

final class _SessionGates {
  final materializing = Completer<void>();
  Completer<void>? materialization;
  Completer<void>? closeGate;
  Object? closeError;
  Object? startError;
  Future<void> Function(OrchestrationExecutionHost host)? onStart;
}

// Only the public host facade is used, without Chat or frontend dependencies.
// The Session marker routes model requests by identity, not arrival order.
final class _Execution implements OrchestrationExecution {
  _Execution(
    this.host,
    this.closeGate, {
    this.closeError,
    this.startError,
    this.onStart,
  });
  final OrchestrationExecutionHost host;
  final Completer<void>? closeGate;
  final Object? closeError;
  final Object? startError;
  final Future<void> Function(OrchestrationExecutionHost host)? onStart;
  final closing = Completer<void>();
  final outcomes = <SemanticModelInputItem>[];
  late StrategyModelTurn turn;
  final proposals = <ProviderToolProposal>[];
  int closeCalls = 0;

  @override
  Future<void> start() async {
    if (startError case final error?) throw error;
    if (onStart case final operation?) {
      await operation(host);
      return;
    }
    host.start();
    await nextTurn();
  }

  Future<void> nextTurn() async {
    turn = await host.invokeModel(
      StrategyInferenceMaterial(
        instructions: 'Fixture Session: ${host.sessionId.value}',
        input: outcomes,
      ),
    );
    if (turn.failure case final failure?) {
      host.fail(failure);
      return;
    }
    proposals.addAll(
      turn.output.whereType<ModelToolProposalOutput>().map(
        (item) => item.proposal,
      ),
    );
    if (proposals.isEmpty) {
      host.complete();
      return;
    }
    await advance();
  }

  Future<void> advance() async {
    while (proposals.isNotEmpty) {
      final result = await host.processProposal(
        tools: turn.tools,
        proposal: proposals.removeAt(0),
      );
      if (result is StrategyToolWaiting) return;
      outcomes.add((result as StrategyToolContinuation).item);
    }
    await nextTurn();
  }

  @override
  Future<void> resolveApproval(ToolApprovalResolution resolution) async {
    outcomes.add(await host.resolveApproval(resolution));
    await advance();
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (!closing.isCompleted) closing.complete();
    await closeGate?.future;
    if (closeError case final error?) throw error;
  }
}

final class _Tool implements ModelToolContribution, ToolExecutable {
  int executions = 0;
  ToolEffect effect = ToolEffect.fileMutation;
  String summary = 'Mutate fixture source';
  List<EffectTarget> targets = [
    EffectTarget(
      uri: Uri.parse('file:///source.dart'),
      scope: FileSystemScope.workspace,
    ),
  ];
  Completer<void>? gate;
  final entered = Completer<void>();
  Completer<void>? materializeGate;
  final materializing = Completer<void>();
  final sessionGates = <SessionId, Completer<void>>{};
  final sessionEntered = <SessionId, Completer<void>>{};
  final executedSessions = <SessionId>[];

  Future<void> enteredFor(Session session) =>
      sessionEntered.putIfAbsent(session.id, Completer<void>.new).future;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    if (!materializing.isCompleted) materializing.complete();
    await materializeGate?.future;
    return [
      ToolRegistration(
        definition: ToolDefinition(
          id: _effectToolId,
          description: 'Test effect',
        ),
        modelDefinition: ModelToolDefinition(
          alias: 'test_effect',
          description: 'Test effect',
          argumentsSchema: const {'type': 'object'},
        ),
        executable: this,
      ),
    ];
  }

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> arguments) =>
      CanonicalToolArguments(arguments);
  @override
  void validateBinding() {}
  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async =>
      EffectDescription(effects: [effect], targets: targets, summary: summary);
  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    executions++;
    executedSessions.add(context.sessionId);
    if (!entered.isCompleted) entered.complete();
    final entry = sessionEntered.putIfAbsent(
      context.sessionId,
      Completer<void>.new,
    );
    if (!entry.isCompleted) entry.complete();
    await gate?.future;
    await sessionGates[context.sessionId]?.future;
    yield ToolExecutionProgress(
      ToolProgress(kind: ToolProgressKind.stdout, content: 'fixture progress'),
    );
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.success,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Executed fixture effect',
        hostData: const {
          'nested': [1, true, null],
        },
        hostDiagnostic: 'private diagnostic',
        cause: StateError('private diagnostic'),
      ),
    );
  }
}

final class _EnvironmentChannel implements AdeleStreamChannel {
  static const sourcePath = 'lib/example.dart';
  static const initialText = 'final value = "before";\n';
  String text = initialText;
  String revision = 'source-revision';
  final reads = <Map<String, Object?>>[];
  final writes = <Map<String, Object?>>[];
  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    switch (method) {
      case environmentProviderServiceEstablishId:
        return {'providerState': <String, Object?>{}, 'initialState': null};
      case environmentProviderServiceReadFileId:
        expect(payload['relativePath'], sourcePath);
        reads.add(payload);
        return {
          'relativePath': sourcePath,
          'text': text,
          'sizeBytes': utf8.encode(text).length,
          'revision': revision,
        };
      case environmentProviderServiceReplaceExistingTextFileId:
        expect(payload['relativePath'], sourcePath);
        expect(payload['expectedRevision'], revision);
        writes.add(payload);
        text = payload['replacementText']! as String;
        revision = 'written-${writes.length}';
        return {'revision': revision};
      default:
        throw StateError('Unexpected Environment request $method');
    }
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) =>
      throw UnimplementedError();
}

final class _RunIds implements RunIdSource {
  final values = <RunId>[];
  @override
  RunId nextRunId() {
    final id = RunId('execution-${values.length + 1}');
    values.add(id);
    return id;
  }
}

final class _ModelChannel implements AdeleStreamChannel {
  final calls = <_ModelCall>[];
  bool closed = false;
  Completer<void> changed = Completer<void>();

  void close() {
    closed = true;
    for (final call in calls) {
      unawaited(call.events.close());
    }
  }

  Future<_ModelCall> callAt(int index) async {
    while (calls.length <= index) {
      await changed.future;
    }
    return calls[index];
  }

  Future<_ModelCall> callFor(Session session, [int index = 0]) async {
    while (true) {
      final matching = calls
          .where(
            (call) =>
                call.request['instructions'] ==
                'Fixture Session: ${session.id.value}',
          )
          .toList();
      if (matching.length > index) return matching[index];
      await changed.future;
    }
  }

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) =>
      throw UnimplementedError();
  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) {
    expect(method, modelProviderServiceInvokeId);
    if (closed) return const Stream<Object?>.empty();
    final call = _ModelCall(payload['request']! as Map<String, Object?>);
    calls.add(call);
    changed.complete();
    changed = Completer<void>();
    return call.events.stream;
  }
}

final class _ModelCall {
  _ModelCall(this.request);
  final Map<String, Object?> request;
  final events = StreamController<Object?>();
  void answer() => events.add({
    'kind': 'output',
    'observation': null,
    'terminal': null,
    'output': {
      'kind': 'text',
      'text': 'Answer',
      'itemId': 'answer-id',
      'toolProposal': null,
      'nativeMetadata': null,
      'nativePresentation': null,
    },
  });
  void native({String opaque = 'private-replay-data'}) => events.add({
    'kind': 'output',
    'observation': null,
    'terminal': null,
    'output': {
      'kind': 'nativeItem',
      'text': null,
      'toolProposal': null,
      'itemId': 'native-fixture',
      'nativeMetadata': {
        'kind': 'dev.adele.test.native',
        'compatibility': <String, Object?>{},
        'data': {'private': opaque},
      },
      'nativePresentation': {
        'kind': 'dev.adele.test.summary',
        'compactText': 'Safe native summary',
        'data': {'text': 'Safe native summary'},
      },
    },
  });
  Iterable<Map<String, Object?>> get outcomes =>
      (request['input']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .where((item) => item['kind'] == 'toolOutcome')
          .map((item) => item['toolOutcome']! as Map<String, Object?>);
  void propose(
    String callId, {
    String alias = 'test_effect',
    Map<String, Object?> arguments = const {},
  }) => events.add({
    'kind': 'output',
    'observation': null,
    'terminal': null,
    'output': {
      'kind': 'toolProposal',
      'text': null,
      'toolProposal': {'callId': callId, 'name': alias, 'arguments': arguments},
      'itemId': callId,
      'nativeMetadata': null,
      'nativePresentation': null,
    },
  });
  void settle({
    bool fails = false,
    String? replayScope,
    Map<String, Object?>? affinityState,
    Map<String, Object?> failure = const {
      'kind': 'rateLimited',
      'providerCode': '429',
      'providerMessage': 'Fixture failure',
      'providerDetails': <String, Object?>{},
    },
  }) => events.add({
    'kind': 'terminal',
    'observation': null,
    'output': null,
    'terminal': {
      'settlement': fails ? 'failed' : 'completed',
      'incompleteReason': null,
      'failure': fails ? failure : null,
      'providerStopReason': 'stop',
      'usage': null,
      'effectiveModel': 'fixture-model',
      'responseId': 'fixture-response',
      'requestId': null,
      'nativeState': null,
      'affinityState': affinityState,
      'replayScope': replayScope,
    },
  });
}
