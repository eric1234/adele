@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../support/normal_product_chat.dart' as chat;
import '../support/prepared_normal_product.dart' as normal;
import '../support/review_workspace_fixture.dart';

// Keep the retained scenarios' shorthand for these frequently used fixtures.
const _chatPluginId = normal.chatPluginId;
const _session = normal.currentSession;
const _terminalUntil = normal.terminalUntil;
const _terminalTap = normal.terminalTap;
const _pumpUntil = normal.pumpUntil;
const _tap = normal.tap;
const _composer = normal.composer;
const _sessionRow = normal.sessionRow;
const _breadcrumb = normal.breadcrumb;
const _composerState = chat.composerState;
const _composerMarkdown = chat.composerMarkdown;
const _plainMarkdown = chat.plainMarkdown;
const _enterComposer = chat.enterComposer;
const _send = chat.sendChat;
const _rethrowEndpointFailure = chat.rethrowEndpointFailure;
const _userInput = chat.userInput;
const _message = chat.assistantMessage;
const _output = chat.writeResponseOutput;
const _sse = chat.writeResponseEvent;
const _call = chat.responseFunctionCall;
const _expectActiveWorkExitConfirmation =
    normal.expectActiveWorkExitConfirmation;
const _expectIncompleteExitConfirmation =
    normal.expectIncompleteExitConfirmation;

void main() {
  final prepared = _PreparedProduct(Directory.current.parent);
  final reviewFixture = ReviewWorkspaceFixture(prepared.repositoryRoot);
  setUpAll(() async {
    try {
      await prepared.prepare();
    } on PluginBuildFailure catch (error) {
      fail(
        '$error\n${error.diagnostic?.stdoutText}\n${error.diagnostic?.stderrText}',
      );
    }
  });

  testWidgets(
    'normal startup accepts additional unrelated frontend contributions',
    (tester) => tester.runAsync(() async {
      final fixture = await normal.NormalProductFixture.create();
      final additionalSource = fixture.runtime.extensions.register(
        point: displaySourceFileContributions,
        id: ExtensionId('test.additional-source'),
        value: DisplaySourceFileContribution(
          display: (_) async =>
              throw StateError('Must not select this provider.'),
        ),
      );
      addTearDown(additionalSource.close);
      final root = await prepared.copyInstallations(fixture.directory);
      // Reuse compiled stock factories with distinct test-only semantic IDs.
      // Both additions activate through the ordinary prepared catalog before
      // launch can observe the required Task Browser registration.
      for (final (owner, presentation) in [
        (
          normal.filesystemPluginId,
          {
            'role': 'toolActivity',
            'library':
                'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
            'toolId': 'test.additional-tool',
            'inspectionExtensionId': 'test.additional-tool.inspection',
            // The two roles register at independent extension points.
            'compactExtensionId': 'test.additional-tool.inspection',
            'inspectionEntrypoint': 'buildReadFileInspection',
            'compactEntrypoint': 'buildReadFileCompact',
          },
        ),
        (
          normal.openAiPluginId,
          {
            'role': 'modelNativeActivity',
            'library': 'package:openai_frontend/openai_frontend.dart',
            'presentationKind': 'test.additional-model-kind',
            'inspectionExtensionId': 'test.additional-model.inspection',
            'compactExtensionId': 'test.additional-model.compact',
            'inspectionEntrypoint': 'buildOpenAiReasoningInspection',
            'compactEntrypoint': 'buildOpenAiReasoningCompact',
          },
        ),
      ]) {
        final manifest = File(
          '${root.path}/$owner/adele_plugin.installation.json',
        );
        final json =
            jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        (json['components']['frontend']['presentations'] as List<dynamic>).add(
          presentation,
        );
        await manifest.writeAsString(jsonEncode(json));
      }
      try {
        await fixture.launch(
          tester,
          prepared,
          root: root,
          configureModel: false,
        );
        final extensions = fixture.runtime.extensions;
        expect(fixture.runtime.plugins.catalog!.issues, isEmpty);
        expect(
          ToolActivityInspectionResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          ToolActivityCompactPresentationResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          () => DisplaySourceFileResolver(extensions).resolve(),
          throwsA(isA<AmbiguousDisplaySourceFile>()),
        );
        expect(
          ModelNativeActivityPresentationResolver(
            extensions,
          ).resolve('test.additional-model-kind').id.value,
          'test.additional-model.inspection',
        );
        normal.expectRequiredActivityPresentations(extensions);
        expect(find.text('Open Local Directory...'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }),
  );

  for (final rejectLatest in [false, true]) {
    testWidgets(
      'prepared Chat navigation ${rejectLatest ? 'retains the Session after draft failure and retries' : 'awaits the latest draft before leaving'}',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await normal.NormalProductFixture.create();
        final root = await prepared.copyInstallations(fixture.directory);
        await prepared.gatedChat.copy(
          '${root.path}/$_chatPluginId/backend.aot',
        );
        final firstArrived = Completer<void>();
        final latestArrived = Completer<void>();
        final releaseFirst = Completer<void>();
        final releaseLatest = Completer<void>();
        final failures = <(Object, StackTrace)>[];
        final writes = <String>[];
        const firstDraft = 'Older draft';
        const latestDraft = '  Latest unsent draft:\tpreserve exactly  ';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            final body =
                jsonDecode(await utf8.decoder.bind(request).join()) as Map;
            final content = (body['parameters'] as Map)[':draft'] as String;
            writes.add(content);
            switch (writes.length) {
              case 1:
                expect(content, firstDraft);
                firstArrived.complete();
                await releaseFirst.future;
              case 2:
                expect(content, _plainMarkdown(latestDraft));
                latestArrived.complete();
                await releaseLatest.future;
                if (rejectLatest) {
                  request.response.statusCode = HttpStatus.conflict;
                }
              case 3:
                expect(rejectLatest, isTrue);
                expect(content, _plainMarkdown(latestDraft));
              default:
                fail('Unexpected automatic draft retry ${writes.length}.');
            }
          } on Object catch (error, stack) {
            failures.add((error, stack));
            request.response.statusCode = HttpStatus.internalServerError;
          } finally {
            await request.response.close();
          }
        });
        addTearDown(() async {
          await subscription.cancel();
          await server.close(force: true);
        });
        await fixture.launch(
          tester,
          prepared,
          root: root,
          endpoint: server,
          startupArguments: {
            _chatPluginId: [
              'http://${server.address.address}:${server.port}/draft',
            ],
          },
        );
        addTearDown(() {
          if (!releaseFirst.isCompleted) releaseFirst.complete();
          if (!releaseLatest.isCompleted) releaseLatest.complete();
        });
        expect(find.byType(MainContentHost), findsNothing);
        await fixture.openTask(tester);
        // The gated backend intentionally has no optional strategy display name.
        await _tap(tester, 'New ${chatStrategyId.value} Session');
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        final session = _session(tester);
        final task = fixture.shell(tester).task!;
        final console = tester
            .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
            .controller;
        expect(console.session, same(session));
        expect(session, same(fixture.runtime.store.session(session.id)));
        final connection = fixture.runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == _chatPluginId,
            )
            .connection!;
        final chat = normal.chatClient(connection);
        await _enterComposer(tester, firstDraft);
        await firstArrived.future.timeout(const Duration(seconds: 15));
        await _enterComposer(tester, latestDraft);
        await _breadcrumb(
          tester,
          rejectLatest ? 'project-breadcrumb' : 'task-breadcrumb',
        );
        expect(fixture.shell(tester).navigating, isTrue);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(fixture.shell(tester).task, same(task));
        expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
        // Chat serializes reads behind its draft write. Observe the transaction
        // gates here, then assert durable content after releasing them.
        expect(writes, [firstDraft]);
        releaseFirst.complete();
        await latestArrived.future.timeout(const Duration(seconds: 15));
        await tester.pump();
        expect(fixture.shell(tester).navigating, isTrue);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
        expect(fixture.runIds.values, isEmpty);
        expect(fixture.runtime.store.runsForSession(session.id), isEmpty);
        releaseLatest.complete();
        await _pumpUntil(tester, () => !fixture.shell(tester).navigating);
        _rethrowEndpointFailure(failures);
        if (rejectLatest) {
          expect(_session(tester), same(session));
          expect(console.session, same(session));
          expect(fixture.shell(tester).task, same(task));
          expect(fixture.status(tester).unavailableReason, isNull);
          expect(_composerState(tester).editable, isTrue);
          expect(
            tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Send'))
                .onPressed,
            isNotNull,
          );
          expect(
            find.text(
              'Could not leave this Session. Save pending changes and try again.',
            ),
            findsOneWidget,
          );
          expect(
            find.text('Draft was not saved. Your text is preserved.'),
            findsOneWidget,
          );
          expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
          expect(
            (await chat.snapshot(session.id.value)).draftRequest,
            firstDraft,
          );
          expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
          // Retrying navigation must use the same still-live prepared view and
          // owning backend route, not a replacement Session or a lost draft.
          await _breadcrumb(tester, 'project-breadcrumb');
          await _pumpUntil(
            tester,
            () => find.byType(MainContentHost).evaluate().isEmpty,
          );
          expect(fixture.shell(tester).task, isNull);
          expect(writes, [
            firstDraft,
            _plainMarkdown(latestDraft),
            _plainMarkdown(latestDraft),
          ]);
          await _tap(tester, task.title);
          await _pumpUntil(
            tester,
            () => fixture.shell(tester).task?.id == task.id,
          );
        } else {
          expect(find.byType(MainContentHost), findsNothing);
          expect(fixture.shell(tester).task, same(task));
          expect(writes, [firstDraft, _plainMarkdown(latestDraft)]);
        }
        expect(find.byType(MainContentHost), findsNothing);
        expect(console.session, isNull);
        expect(fixture.shell(tester).navigationError, isNull);
        expect(
          (await chat.snapshot(session.id.value)).draftRequest,
          _plainMarkdown(latestDraft),
        );
        expect((await chat.snapshot(session.id.value)).entries, isEmpty);
        await normal.openSession(tester, session.id);
        await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
        expect(_session(tester), same(session));
        expect(console.session, same(session));
        expect(_composerMarkdown(tester), _plainMarkdown(latestDraft));
        expect(fixture.runtime.store.sessionsForTask(task.id), [session]);
        expect(
          _composerState(
            tester,
          ).document.root.children.single.delta!.toPlainText(),
          latestDraft,
        );
        expect(fixture.runIds.values, isEmpty);
        expect(connection.isClosed, isFalse);
        expect(tester.takeException(), isNull);
        _rethrowEndpointFailure(failures);
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }),
      timeout: const Timeout(Duration(seconds: 60)),
    );
  }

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
        final fixture = await normal.NormalProductFixture.create();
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
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, Object?>;
            requests++;
            expect(
              requests,
              1,
              reason: 'Closing cannot initiate another model turn.',
            );
            expect(body['input'], [_userInput('Shutdown fixture')]);
            arrived.complete();
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            if (waiting) {
              _output(
                request.response,
                _call('unresolved', 'run_command', chat.gitDiffCheckArguments),
              );
            } else {
              await release.future;
              _output(
                request.response,
                _message('late-final', 'Late accepted answer.'),
              );
            }
            _sse(request.response, {
              'type': 'response.completed',
              'response': {'id': 'shutdown-response', 'model': 'gpt-6-astra'},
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
            endpoint: server,
            exitTimeout: exitTimeout,
            exitPreflightThreshold: const Duration(milliseconds: 100),
          );
          addTearDown(() {
            if (!release.isCompleted) release.complete();
          });
          await fixture.openTask(tester);
          await _tap(tester, 'New Chat Session');
          await _send(tester, 'Shutdown fixture');
          await arrived.future.timeout(const Duration(seconds: 15));
          _rethrowEndpointFailure(errors);
          final runtime = fixture.runtime;
          final palette = CommandResolver(
            runtime.extensions,
          ).resolve(showCommandPaletteCommandId);
          final session = _session(tester);
          final console = tester
              .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
              .controller;
          final connection = runtime.plugins.backends
              .singleWhere(
                (backend) =>
                    backend.installation.metadata.id.value == _chatPluginId,
              )
              .connection!;
          final chat = normal.chatClient(connection);
          expect(
            (await chat.snapshot(session.id.value)).entries.single.content,
            'Shutdown fixture',
          );
          expect(fixture.runIds.values, hasLength(1));
          final runId = fixture.runIds.values.single;
          if (waiting) {
            await _pumpUntil(
              tester,
              () => fixture.status(tester).pendingApproval != null,
            );
          }
          final hiddenStatus = fixture.status(tester);
          await _breadcrumb(tester, 'task-breadcrumb');
          await _pumpUntil(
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
          await _tap(tester, 'New Chat Session');
          await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
          final selected = _session(tester);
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
              tester.element(normal.chatView()).visitAncestorElements((
                element,
              ) {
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
              await _pumpUntil(tester, () => _composer().evaluate().isEmpty);
              expect(find.text('Frontend unavailable.'), findsOneWidget);
            }
            expect(_session(tester), same(selected));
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
              await _expectIncompleteExitConfirmation(tester);
              expect(find.text('Exit with active work?'), findsNothing);
              expect(connection.isClosed, isFalse);
              expect(palette.binding.validate, returnsNormally);
              expect(runtime.store.runRecord(runId), isNull);
              if (decline) {
                await _terminalTap(tester, find.text('Keep Working'));
                expect(await exiting, AppExitResponse.cancel);
                expect(_session(tester), same(selected));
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
                await _expectIncompleteExitConfirmation(tester);
              }
              await _terminalTap(tester, find.text('Exit Anyway'));
            }
            await _expectActiveWorkExitConfirmation(tester);
            expect(exited, isFalse);
            expect(palette.binding.validate, returnsNormally);
            expect(_session(tester), same(selected));
            expect(console.session, same(selected));
            expect(connection.isClosed, isFalse);
            expect(runtime.plugins.state, ApplicationPluginState.ready);
            expect(release.isCompleted, isFalse);
            expect(diagnostics, isEmpty);
            if (decline) {
              await _terminalTap(tester, find.text('Keep Working'));
              expect(await exiting, AppExitResponse.cancel);
              expect(palette.availability, CommandAvailability.enabled);
              expect(connection.isClosed, isFalse);
              expect(runtime.store.runRecord(runId), isNull);
              expect(runtime.lifecycle.runActivity(runId), isNull);
              await _breadcrumb(tester, 'task-breadcrumb');
              await _terminalUntil(
                tester,
                () => _sessionRow(session.id).evaluate().isNotEmpty,
                'original Session is available after declining exit',
              );
              await normal.openSession(tester, session.id);
              await _pumpUntil(tester, () => _composer().evaluate().isNotEmpty);
              expect(_session(tester), same(session));
              expect(fixture.status(tester).isAdvancing, isTrue);
              expect(fixture.status(tester).failureMessage, isNull);
              release.complete();
              await _terminalUntil(
                tester,
                () =>
                    find.text('Late accepted answer.').evaluate().isNotEmpty &&
                    !fixture.status(tester).isAdvancing,
                'same gated Run completes after Keep Working',
              );
              const draft = 'Still editable after Keep Working.';
              await _enterComposer(tester, draft);
              await _terminalUntil(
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
              await _expectIncompleteExitConfirmation(tester);
              await _terminalTap(tester, find.text('Exit Anyway'));
              expect(
                await retry.timeout(const Duration(seconds: 30)),
                AppExitResponse.exit,
              );
              expect(find.text('Exit with active work?'), findsNothing);
            } else {
              final exitClock = Stopwatch()..start();
              await _terminalTap(tester, find.text('Exit ADELE'));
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
                expect(_session(tester), same(selected));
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
              expect(find.text('Late accepted answer.'), findsNothing);
            }
          }
          expect(palette.availability, CommandAvailability.disabled);
          expect(console.isClosed, isTrue);
          await _pumpUntil(
            tester,
            () => runtime.plugins.state == ApplicationPluginState.closed,
          );
          _rethrowEndpointFailure(errors);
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

final class _PreparedProduct extends normal.PreparedNormalProduct {
  _PreparedProduct(super.repositoryRoot);
  File get gatedChat => File('${directory.path}/gated-chat.aot');

  @override
  Future<void> prepare() async {
    await super.prepare();
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint: 'app/test/support/gated_chat_backend.dart',
      artifact: gatedChat,
      stage: 'normal-chatgpt-gated-storage',
    );
  }
}
