import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';
import '../../test/support/review_workspace_fixture.dart';

void registerShutdownWorkbenchCases(
  PreparedNormalProduct prepared,
  ReviewWorkspaceFixture reviewFixture,
) {
  // Exercise the actual application callback with work owned by an unpresented
  // Session, including retirement of its frontend independently of execution.
  for (final shutdown in [
    'cooperative',
    'deadline',
    'keep working',
    'approval disposal',
    'approval exit',
  ]) {
    final waiting = shutdown.startsWith('approval');
    final forced = shutdown == 'deadline';
    final decline = shutdown == 'keep working';
    final dispose = shutdown == 'approval disposal';
    testWidgets(
      'hidden installed Session ${switch (shutdown) {
        'cooperative' => 'frontend retirement preserves accepted model work until exit drains before backend shutdown',
        'deadline' => 'confirmed hung model exit reaches one deadline without fabricated outcomes or late duplicates',
        'keep working' => 'Keep Working declines hung model exit and the same Run completes',
        'approval disposal' => 'disposal abandons waiting approval',
        _ => 'confirmed exit abandons waiting approval without deciding or executing it',
      }}',
      (tester) => tester.runAsync(() async {
        final fixture = await NormalProductFixture.create();
        final arrived = Completer<void>();
        final release = Completer<void>();
        final responseSettled = Completer<void>();
        final errors = <(Object, StackTrace)>[];
        final diagnostics = <FlutterErrorDetails>[];
        final originalOnError = FlutterError.onError;
        const deadlineMessage =
            'Application exit deadline reached; resource release and in-flight work may be incomplete.';
        FlutterError.onError = (details) {
          if (details.exception case TimeoutException(
            message: deadlineMessage,
          )) {
            diagnostics.add(details);
          } else {
            originalOnError?.call(details);
          }
        };
        addTearDown(() => FlutterError.onError = originalOnError);
        final exitTimeout = forced
            ? const Duration(milliseconds: 250)
            : const Duration(seconds: 30);
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            final body = await readWorkbenchModelRequest(request);
            requests++;
            expect(
              requests,
              1,
              reason: 'Closing cannot initiate another model turn.',
            );
            expect(body['input'], [userInput('Shutdown fixture')]);
            arrived.complete();
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            if (waiting) {
              writeResponseOutput(
                request.response,
                responseFunctionCall(
                  'unresolved',
                  'run_command',
                  gitDiffCheckArguments,
                ),
              );
            } else {
              await release.future;
              writeResponseOutput(
                request.response,
                assistantMessage('late-final', 'Late accepted answer.'),
              );
            }
            writeResponseEvent(request.response, {
              'type': 'response.completed',
              'response': {'id': 'shutdown-response', 'model': workbenchModel},
            });
          } on Object catch (error, stack) {
            if (!forced ||
                (error is! SocketException && error is! HttpException)) {
              errors.add((error, stack));
            }
            if (!arrived.isCompleted) arrived.complete();
          } finally {
            try {
              await request.response.close();
            } on Object catch (error, stack) {
              if (!forced ||
                  (error is! SocketException && error is! HttpException)) {
                errors.add((error, stack));
              }
            } finally {
              if (!responseSettled.isCompleted) responseSettled.complete();
            }
          }
        });
        addTearDown(() async {
          await subscription.cancel();
          await server.close(force: true);
        });
        try {
          Directory? root;
          if (forced || decline) {
            root = await prepared.copyInstallations(fixture.directory);
            await reviewFixture.install(root, stalledExit: true);
          }
          await fixture.launch(
            tester,
            prepared,
            root: root,
            modelPreference: await fixture.prepareOpenAiModel(
              root ?? prepared.root,
              server,
            ),
            exitTimeout: exitTimeout,
            exitPreflightThreshold: const Duration(milliseconds: 100),
          );
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          await fixture.openTask(tester);
          await tap(tester, 'New Chat Session');
          await sendChat(tester, 'Shutdown fixture');
          await arrived.future.timeout(const Duration(seconds: 15));
          rethrowEndpointFailure(errors);
          final runtime = fixture.runtime;
          final palette = CommandResolver(
            runtime.extensions,
          ).resolve(showCommandPaletteCommandId);
          final session = currentSession(tester);
          final console = tester
              .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
              .controller;
          final connection = runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == chatPluginId,
              )
              .connection!;
          final chat = chatClient(connection);
          expect(
            (await chat.snapshot(session.id.value)).entries.single.content,
            'Shutdown fixture',
          );
          expect(fixture.runIds.values, hasLength(1));
          final runId = fixture.runIds.values.single;
          if (waiting) {
            await pumpUntil(
              tester,
              () => fixture.status(tester).pendingApproval != null,
            );
          }
          final hiddenStatus = fixture.status(tester);
          await breadcrumb(tester, 'task-breadcrumb');
          await pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(console.session, isNull);
          // At the default small viewport, the existing Session row can put
          // creation below the detail ListView's built children. Mount it by
          // scrolling this pane, rather than polling for an off-screen element.
          final taskDetail = find.ancestor(
            of: find.text('Primary Environment'),
            matching: find.byType(Scrollable),
          );
          expect(taskDetail, findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('New Chat Session'),
            120,
            scrollable: taskDetail,
            maxScrolls: 8,
          );
          await tap(tester, 'New Chat Session');
          await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
          final selected = currentSession(tester);
          expect(selected.id, isNot(session.id));
          expect(console.session, same(selected));
          expect(fixture.status(tester).pendingApproval, isNull);
          expect(fixture.status(tester).isAdvancing, isFalse);
          if (dispose) {
            final approval = hiddenStatus.pendingApproval!;
            await tester.pumpWidget(const SizedBox.shrink());
            expect(palette.availability, CommandAvailability.disabled);
            hiddenStatus.onDecision(approval, true);
            hiddenStatus.onDecision(approval, false);
          } else {
            if (!decline && !waiting) {
              PreparedFrontend? generation;
              // Retire the shared Chat frontend through B's actual pane while
              // A's accepted Run is hidden. Neither pane owns that Run.
              tester.element(chatView()).visitAncestorElements((element) {
                if (element.widget.key case ValueKey(
                  value: (
                    final PreparedFrontend owner,
                    String _,
                    String _,
                    Key? _,
                  ),
                )) {
                  generation = owner;
                  return false;
                }
                return true;
              });
              expect(generation, isNotNull);
              generation!.invalidate();
              await pumpUntil(tester, () => composer().evaluate().isEmpty);
              expect(find.text('Frontend unavailable.'), findsOneWidget);
            }
            expect(currentSession(tester), same(selected));
            expect(console.session, same(selected));
            expect(palette.availability, CommandAvailability.enabled);
            expect(connection.isClosed, isFalse);
            expect(runtime.plugins.state, ApplicationPluginState.ready);
            expect(runtime.store.runRecord(runId), isNull);
            expect(runtime.lifecycle.runActivity(runId), isNull);
            expect(
              (await chat.snapshot(session.id.value)).entries,
              hasLength(1),
            );
            expect(fixture.runIds.values, hasLength(1));
            expect(requests, 1);
            var exited = false;
            var exiting = requestExitWithStalledCheck(tester).then((result) {
              exited = true;
              return result;
            });
            if (forced || decline) {
              await expectIncompleteExitConfirmation(tester);
              expect(find.text('Exit with active work?'), findsNothing);
              expect(connection.isClosed, isFalse);
              expect(palette.binding.validate, returnsNormally);
              expect(runtime.store.runRecord(runId), isNull);
              if (decline) {
                await terminalTap(tester, find.text('Keep Working'));
                expect(await exiting, AppExitResponse.cancel);
                expect(currentSession(tester), same(selected));
                expect(console.session, same(selected));
                expect(runtime.store.session(session.id), same(session));
                expect(runtime.plugins.state, ApplicationPluginState.ready);
                expect(palette.availability, CommandAvailability.enabled);
                // A new attempt is independent of the never-completing check.
                exited = false;
                exiting = requestExitWithStalledCheck(tester).then((value) {
                  exited = true;
                  return value;
                });
                await expectIncompleteExitConfirmation(tester);
              }
              await terminalTap(tester, find.text('Exit Anyway'));
            }
            await expectActiveWorkExitConfirmation(tester);
            expect(exited, isFalse);
            expect(palette.binding.validate, returnsNormally);
            expect(currentSession(tester), same(selected));
            expect(console.session, same(selected));
            expect(connection.isClosed, isFalse);
            expect(runtime.plugins.state, ApplicationPluginState.ready);
            expect(release.isCompleted, isFalse);
            expect(diagnostics, isEmpty);
            if (decline) {
              await terminalTap(tester, find.text('Keep Working'));
              expect(await exiting, AppExitResponse.cancel);
              expect(palette.availability, CommandAvailability.enabled);
              expect(connection.isClosed, isFalse);
              expect(runtime.store.runRecord(runId), isNull);
              expect(runtime.lifecycle.runActivity(runId), isNull);
              await breadcrumb(tester, 'task-breadcrumb');
              await terminalUntil(
                tester,
                () => sessionRow(session.id).evaluate().isNotEmpty,
                'original Session is available after declining exit',
              );
              await openSession(tester, session.id);
              await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
              expect(currentSession(tester), same(session));
              expect(fixture.status(tester).isAdvancing, isTrue);
              expect(fixture.status(tester).failureMessage, isNull);
              release.complete();
              await terminalUntil(
                tester,
                () =>
                    chatMessageText(
                      'Late accepted answer.',
                    ).evaluate().isNotEmpty &&
                    !fixture.status(tester).isAdvancing,
                'same gated Run completes after Keep Working',
              );
              const draft = 'Still editable after Keep Working.';
              await enterComposer(tester, draft);
              await terminalUntil(
                tester,
                () async =>
                    (await chat.snapshot(session.id.value)).draftRequest ==
                    draft,
                'same Session remains usable after declining active-work exit',
              );
              expect(fixture.runIds.values, [runId]);
              expect(requests, 1);
              final snapshot = await chat.snapshot(session.id.value);
              expect(snapshot.entries.map((entry) => entry.content), [
                'Shutdown fixture',
                'Late accepted answer.',
              ]);
              expect(snapshot.entries.map((entry) => entry.runId), [
                runId.value,
                null,
              ]);
              expect(console.session, same(session));
              final retry = requestExitWithStalledCheck(tester);
              await expectIncompleteExitConfirmation(tester);
              await terminalTap(tester, find.text('Exit Anyway'));
              expect(
                await retry.timeout(const Duration(seconds: 30)),
                AppExitResponse.exit,
              );
              expect(find.text('Exit with active work?'), findsNothing);
            } else {
              final exitClock = Stopwatch()..start();
              await terminalTap(tester, find.text('Exit ADELE'));
              if (forced) {
                expect(
                  await exiting.timeout(const Duration(seconds: 5)),
                  AppExitResponse.exit,
                );
                expect(exitClock.elapsed, greaterThanOrEqualTo(exitTimeout));
                expect(exitClock.elapsed, lessThan(const Duration(seconds: 5)));
                expect(release.isCompleted, isFalse);
                expect(diagnostics, hasLength(1));
                expect(
                  (diagnostics.single.exception as TimeoutException).duration,
                  exitTimeout,
                );
                expect(runtime.store.runRecord(runId), isNull);
                expect(runtime.lifecycle.runActivity(runId), isNull);
                expect(
                  runtime.plugins.state,
                  anyOf(
                    ApplicationPluginState.closing,
                    ApplicationPluginState.closed,
                  ),
                  reason: 'Backend retirement must start before model release.',
                );
                // Delivery after the deadline cannot invent completion/failure,
                // start another turn, or publish another selection or warning.
                release.complete();
                await responseSettled.future.timeout(
                  const Duration(seconds: 15),
                );
              } else if (waiting) {
                final approval = hiddenStatus.pendingApproval!;
                hiddenStatus.onDecision(approval, true);
                hiddenStatus.onDecision(approval, false);
                expect(
                  await exiting.timeout(const Duration(seconds: 30)),
                  AppExitResponse.exit,
                );
              } else {
                expect(exited, isFalse);
                expect(palette.availability, CommandAvailability.disabled);
                expect(console.isClosed, isTrue);
                expect(console.session, same(selected));
                expect(runtime.plugins.state, ApplicationPluginState.ready);
                expect(connection.isClosed, isFalse);
                expect(currentSession(tester), same(selected));
                expect(find.text('Frontend unavailable.'), findsOneWidget);
                expect(
                  (await chat.snapshot(session.id.value)).entries,
                  hasLength(1),
                );
                release.complete();
                expect(
                  await exiting.timeout(const Duration(seconds: 30)),
                  AppExitResponse.exit,
                );
              }
              expect(chatMessageText('Late accepted answer.'), findsNothing);
            }
          }
          expect(palette.availability, CommandAvailability.disabled);
          expect(console.isClosed, isTrue);
          await pumpUntil(
            tester,
            () => runtime.plugins.state == ApplicationPluginState.closed,
          );
          rethrowEndpointFailure(errors);
          expect(requests, 1);
          expect(fixture.runIds.values, hasLength(1));
          expect(
            runtime.store.runRecord(runId)?.state,
            waiting || forced ? isNull : RunTerminalState.completed,
          );
          expect(
            runtime.lifecycle.runActivitiesForSession(session.id),
            waiting || forced ? isEmpty : hasLength(1),
          );
          expect(runtime.store.runsForSession(selected.id), isEmpty);
          if (waiting) {
            final approval = hiddenStatus.pendingApproval!;
            hiddenStatus.onDecision(approval, true);
            hiddenStatus.onDecision(approval, false);
          }
          expect(connection.isClosed, isTrue);
          expect(
            runtime.extensions.discover(orchestrationStrategyContributions),
            isEmpty,
          );
          await expectLater(
            chat.snapshot(session.id.value),
            throwsA(isA<PluginConnectionClosed>()),
          );
          expect(
            await tester.binding.handleRequestAppExit(),
            AppExitResponse.exit,
          );
          await tester.pumpWidget(const SizedBox.shrink());
          expect(console.isClosed, isTrue);
          expect(requests, 1);
          expect(fixture.runIds.values, [runId]);
          expect(diagnostics, hasLength(forced ? 1 : 0));
          expect(tester.takeException(), isNull);
        } finally {
          if (!release.isCompleted) release.complete();
          // A failed assertion must not leave the new confirmation blocking
          // fixture teardown. Release the gate and use ordinary disposal cleanup.
          await tester.pumpWidget(const SizedBox.shrink());
          await fixture.runtime.close();
        }
      }),
      timeout: const Timeout(Duration(seconds: 90)),
    );
  }
}
