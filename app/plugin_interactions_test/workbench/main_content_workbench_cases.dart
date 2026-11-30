import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_desktop/frontend/prepared_main_content_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_desktop/ui/shell/adele_shell.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:code_forge/code_forge.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';
import '../../tool/main_content_fixture.dart';

void registerMainContentWorkbenchCases(PreparedNormalProduct prepared) {
  for (final cleanupFailure in [false, true]) {
    testWidgets(
      cleanupFailure
          ? 'normal navigation completes after a contributed pane cleanup failure'
          : 'normal catalog editor panes preserve the stock Chat draft and active Run',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1800, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await NormalProductFixture.create();
        final root = await prepared.copyInstallations(fixture.directory);
        await installMainContentFixture(
          installationRoot: root,
          artifact: await prepared.mainContentFixture(),
        );
        final resources = MainContentFixtureResources();
        addTearDown(resources.dispose);
        final cleanupError = StateError('fixture editor A release failed');
        final cleanupStack = StackTrace.fromString(
          'fixture editor A release stack',
        );
        final released = <String>[];
        final accesses = <bool Function()>[];
        var failRelease = false;
        final mainContentHost = cleanupFailure
            ? PreparedMainContentHost(
                createBinding:
                    ({
                      required installation,
                      required descriptor,
                      required session,
                      required paneId,
                    }) {
                      final binding = resources.host.createBinding!(
                        installation: installation,
                        descriptor: descriptor,
                        session: session,
                        paneId: paneId,
                      );
                      if (binding == null) return null;
                      return PreparedMainContentPaneBinding(
                        ready: binding.ready,
                        requestFocus: binding.requestFocus,
                        createBridge: (isActive) {
                          accesses.add(isActive);
                          return binding.createBridge(isActive);
                        },
                        release: () {
                          released.add(paneId);
                          binding.release?.call();
                          if (failRelease && paneId == 'editor-a') {
                            failRelease = false;
                            Error.throwWithStackTrace(
                              cleanupError,
                              cleanupStack,
                            );
                          }
                        },
                      );
                    },
              )
            : resources.host;
        final releaseResponse = Completer<void>();
        final outbound = <Map<String, Object?>>[];
        final endpointFailures = <(Object, StackTrace)>[];
        const draft = '  Retain this exact draft\twhile editor panes change.  ';
        const answer = 'The original Chat Run completed without replacement.';
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final subscription = server.listen((request) async {
          try {
            expect(request.method, 'POST');
            expect(request.uri.path, '/backend-api/codex/responses');
            final body =
                jsonDecode(await utf8.decoder.bind(request).join())
                    as Map<String, Object?>;
            outbound.add(body);
            expect(
              (body['input']! as List).where((item) => item['role'] == 'user'),
              [userInput(draft)],
            );
            await releaseResponse.future;
            request.response.headers.contentType = ContentType(
              'text',
              'event-stream',
              charset: 'utf-8',
            );
            writeResponseOutput(
              request.response,
              assistantMessage('main-content-answer', answer),
            );
            writeResponseEvent(request.response, {
              'type': 'response.completed',
              'response': {'id': 'main-content-run', 'model': 'gpt-6-astra'},
            });
          } on Object catch (error, stack) {
            endpointFailures.add((error, stack));
          } finally {
            await request.response.close();
          }
        });
        addTearDown(() async {
          await server.close(force: true);
          await subscription.cancel();
        });
        try {
          await fixture.launch(
            tester,
            prepared,
            root: root,
            endpoint: server,
            mainContentHost: mainContentHost,
          );
          final runtime = fixture.runtime;
          expect(runtime.plugins.catalog!.issues, isEmpty);
          final installation = runtime.plugins.catalog!.installations
              .singleWhere(
                (entry) =>
                    entry.metadata.id.value == mainContentFixturePluginId,
              );
          expect(installation.backendArtifactUri, isNull);
          await terminalUntil(
            tester,
            () => runtime.extensions
                .discover(mainContentContributions)
                .any(
                  (entry) =>
                      entry.id == mainContentFixtureDescriptor.extensionId,
                ),
            'synthetic catalog contribution activation',
          );
          expect(
            runtime.extensions
                .discover(mainContentContributions)
                .map((entry) => entry.id),
            unorderedEquals([
              ExtensionId('$chatPluginId.presentation'),
              ExtensionId('$sourceEditorPluginId.main-content'),
              mainContentFixtureDescriptor.extensionId,
            ]),
          );
          expect(resources.editors, isEmpty);
          await fixture.openTask(tester);
          await terminalTap(tester, find.text('New Chat Session'));
          await terminalUntil(
            tester,
            () =>
                composer().evaluate().isNotEmpty &&
                find.byType(CodeForge).evaluate().length == 1,
            'stock Chat and initialized prepared editor A',
          );
          final session = currentSession(tester);
          final chat = chatClient(
            runtime.plugins.backends
                .singleWhere(
                  (backend) =>
                      backend.installation.metadata.id.value == chatPluginId,
                )
                .connection!,
          );
          final view = chatView();
          final chatElement = tester.element(view);
          final chatWidget = tester.widget<$StatefulWidget$bridge>(view);
          final chatState = tester.state(view);
          final chatRuntime = chatWidget.$runtime;
          var owner = composerOwner(tester);
          var state = composerState(tester);
          final editorA = resources.editor(session.id, 'editor-a')!;
          final nativeA = tester.widget<CodeForge>(find.byType(CodeForge));
          final editorElementA = tester.element(find.byType(CodeForge));

          void retainedChat() {
            expect(currentSession(tester), same(session));
            expect(runtime.store.session(session.id), same(session));
            expect(tester.element(view), same(chatElement));
            expect(tester.widget(view), same(chatWidget));
            expect(tester.state(view), same(chatState));
            expect(
              tester.widget<$StatefulWidget$bridge>(view).$runtime,
              same(chatRuntime),
            );
            expect(composerOwner(tester), same(owner));
            expect(composerState(tester), same(state));
            expect(owner.isDisposed, isFalse);
            expect(resources.editor(session.id, 'editor-a'), same(editorA));
            expect(editorA.isDisposed, isFalse);
            final a = find.byWidgetPredicate(
              (widget) =>
                  widget is CodeForge &&
                  identical(widget.controller, nativeA.controller),
            );
            expect(tester.element(a), same(editorElementA));
          }

          Future<void> action(String label) async {
            await terminalTap(tester, find.widgetWithText(TextButton, label));
            retainedChat();
          }

          Future<void> edit(String label) async {
            await action(label);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.home);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await tester.pump();
            // Ordinary native editing, not an interpreted text-mutation backdoor.
            await tester.sendKeyEvent(LogicalKeyboardKey.delete);
            await tester.pump();
          }

          await enterComposer(tester, draft);
          await terminalUntil(
            tester,
            () async =>
                (await chat.snapshot(session.id.value)).draftRequest ==
                plainMarkdown(draft),
            'exact backend draft save',
          );
          await action('Open B');
          await terminalUntil(
            tester,
            () => find.byType(CodeForge).evaluate().length == 2,
            'prepared editor B',
          );
          final editorB = resources.editor(session.id, 'editor-b')!;
          expect(editorB, isNot(same(editorA)));
          final nativeB = tester
              .widgetList<CodeForge>(find.byType(CodeForge))
              .singleWhere(
                (widget) => !identical(widget.controller, nativeA.controller),
              );
          final editorElementB = tester.element(
            find.byWidgetPredicate(
              (widget) =>
                  widget is CodeForge &&
                  identical(widget.controller, nativeB.controller),
            ),
          );
          await action('Rename B');
          expect(find.text('Renamed B'), findsOneWidget);
          await action('Reverse editors');
          expect(
            tester.getTopLeft(find.text('Renamed B')).dx,
            lessThan(tester.getTopLeft(find.text('Editor A')).dx),
          );
          await edit('Focus A');
          expect(editorB.snapshot()['text'], mainContentFixtureTextB);
          await edit('Focus B');
          expect(
            editorA.snapshot()['text'],
            mainContentFixtureTextA.substring(1),
          );
          expect(
            editorB.snapshot()['text'],
            mainContentFixtureTextB.substring(1),
          );
          expect(
            tester.element(
              find.byWidgetPredicate(
                (widget) =>
                    widget is CodeForge &&
                    identical(widget.controller, nativeB.controller),
              ),
            ),
            same(editorElementB),
          );
          // Existing B is focused, not replaced or retitled.
          await action('Open B');
          expect(resources.editor(session.id, 'editor-b'), same(editorB));
          expect(find.text('Renamed B'), findsOneWidget);
          await action('Focus A');
          await action('Remove B');
          expect(editorB.isDisposed, isTrue);
          expect(resources.editor(session.id, 'editor-b'), isNull);
          retainedChat();
          expect(composerMarkdown(tester), plainMarkdown(draft));
          expect(
            (await chat.snapshot(session.id.value)).draftRequest,
            plainMarkdown(draft),
          );
          expect((await chat.snapshot(session.id.value)).entries, isEmpty);
          expect(fixture.runIds.values, isEmpty);
          expect(outbound, isEmpty);

          await terminalTap(tester, find.widgetWithText(TextButton, 'Send'));
          await terminalUntil(
            tester,
            () => outbound.isNotEmpty && fixture.status(tester).isAdvancing,
            'original gated Responses invocation',
          );
          final runId = fixture.runIds.values.single;
          final submitted = await chat.snapshot(session.id.value);
          expect(submitted.entries.single.content, plainMarkdown(draft));
          expect(submitted.entries.single.runId, runId.value);
          expect(runtime.store.runRecord(runId), isNull);
          expect(owner.isDisposed, isTrue);
          expect(composerOwner(tester), isNot(same(owner)));
          expect(composerState(tester), isNot(same(state)));
          owner = composerOwner(tester);
          state = composerState(tester);
          await action('Open B');
          await terminalUntil(
            tester,
            () => find.byType(CodeForge).evaluate().length == 2,
            'fresh B during active Run',
          );
          final reopenedB = resources.editor(session.id, 'editor-b')!;
          expect(reopenedB, isNot(same(editorB)));
          expect(reopenedB.snapshot()['text'], mainContentFixtureTextB);
          await action('Rename B');
          await action('Reverse editors');
          await edit('Focus B');
          await action('Focus A');
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          expect(editorA.snapshot()['text'], mainContentFixtureTextA);
          expect(
            reopenedB.snapshot()['text'],
            mainContentFixtureTextB.substring(1),
          );
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await action('Remove B');
          retainedChat();
          final stillRunning = await chat.snapshot(session.id.value);
          expect(stillRunning.entries.single.id, submitted.entries.single.id);
          expect(stillRunning.entries.single.runId, runId.value);
          expect(runtime.store.runRecord(runId), isNull);
          expect(fixture.runIds.values, [runId]);
          expect(fixture.status(tester).isAdvancing, isTrue);
          expect(fixture.status(tester).failureMessage, isNull);
          expect(outbound, hasLength(1));
          expect(composerMarkdown(tester), '');
          expect((await chat.snapshot(session.id.value)).draftRequest, '');
          expect(
            editorA.snapshot()['text'],
            mainContentFixtureTextA.substring(1),
          );

          if (cleanupFailure) {
            await action('Open B');
            await terminalUntil(
              tester,
              () => find.byType(CodeForge).evaluate().length == 2,
              'second pane before failing departure',
            );
            final departingB = resources.editor(session.id, 'editor-b')!;
            final oldAccesses = accesses.toList();
            final releasedBefore = released.length;
            final oldRename = tester
                .widget<TextButton>(find.widgetWithText(TextButton, 'Rename B'))
                .onPressed!;
            final diagnostics = <FlutterErrorDetails>[];
            final originalOnError = FlutterError.onError;
            FlutterError.onError = (details) {
              if (identical(details.exception, cleanupError)) {
                diagnostics.add(details);
              } else {
                originalOnError?.call(details);
              }
            };
            try {
              failRelease = true;
              await terminalTap(
                tester,
                find.byKey(const ValueKey('task-breadcrumb')),
              );
              await terminalUntil(
                tester,
                () =>
                    find.byType(MainContentHost).evaluate().isEmpty &&
                    find.text('New Chat Session').evaluate().isNotEmpty,
                'usable Task Browser after accepted departure cleanup fails',
              );
            } finally {
              FlutterError.onError = originalOnError;
            }
            final shell = tester.widget<AdeleShell>(find.byType(AdeleShell));
            expect(shell.sessionPresented, isFalse);
            expect(shell.sessionContent, isNull);
            expect(shell.inspection, isNull);
            expect(shell.console, isNull);
            expect(
              find.text(
                'Left the Session, but some presentation resources could not be released.',
              ),
              findsOneWidget,
            );
            expect(
              find.textContaining('Save pending changes and try again'),
              findsNothing,
            );
            expect(diagnostics, hasLength(1));
            expect(diagnostics.single.exception, same(cleanupError));
            expect(
              diagnostics.single.stack.toString(),
              cleanupStack.toString(),
            );
            expect(released.sublist(releasedBefore), ['editor-a', 'editor-b']);
            expect(oldAccesses.every((isActive) => !isActive()), isTrue);
            expect(editorA.isDisposed, isTrue);
            expect(departingB.isDisposed, isTrue);
            expect(resources.editors, isEmpty);
            expect(runtime.store.session(session.id), same(session));
            expect(runtime.store.runRecord(runId), isNull);
            expect(fixture.runIds.values, [runId]);
            expect(outbound, hasLength(1));

            // A deliberate return obtains fresh views of the original running owner.
            await terminalTap(tester, find.text('Open'));
            await terminalUntil(
              tester,
              () =>
                  composer().evaluate().isNotEmpty &&
                  find.byType(CodeForge).evaluate().length == 1,
              'fresh Chat and editor access on return',
            );
            expect(currentSession(tester), same(session));
            expect(tester.state(chatView()), isNot(same(chatState)));
            expect(
              resources.editor(session.id, 'editor-a'),
              isNot(same(editorA)),
            );
            expect(fixture.status(tester).isAdvancing, isTrue);
            expect(oldAccesses.every((isActive) => !isActive()), isTrue);
            await terminalTap(
              tester,
              find.widgetWithText(TextButton, 'Open B'),
            );
            await terminalUntil(
              tester,
              () => find.byType(CodeForge).evaluate().length == 2,
              'fresh second editor on return',
            );
            expect(oldRename, returnsNormally);
            expect(find.text('Editor B'), findsOneWidget);
            expect(find.text('Renamed B'), findsNothing);
            expect(released.length, releasedBefore + 2);
            expect(fixture.runIds.values, [runId]);
            expect(outbound, hasLength(1));
          }

          releaseResponse.complete();
          await terminalUntil(
            tester,
            () =>
                find.text(answer).evaluate().isNotEmpty &&
                !fixture.status(tester).isAdvancing,
            'original Chat Run completion',
          );
          rethrowEndpointFailure(endpointFailures);
          if (!cleanupFailure) retainedChat();
          expect(
            runtime.store.runRecord(runId)!.state,
            RunTerminalState.completed,
          );
          expect(fixture.runIds.values, [runId]);
          expect(outbound, hasLength(1));
          final snapshot = await chat.snapshot(session.id.value);
          expect(snapshot.entries.map((entry) => (entry.role, entry.content)), [
            ('user', plainMarkdown(draft)),
            ('assistant', answer),
          ]);
          expect(snapshot.entries.first.runId, runId.value);
          expect(find.text('Frontend unavailable.'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          failRelease = false;
          // Finish real backend I/O before Flutter's automatic fake-async disposal.
          // Also unblock the model if a preceding assertion failed while gated.
          if (!releaseResponse.isCompleted) releaseResponse.complete();
          await tester.binding.handleRequestAppExit().timeout(
            const Duration(seconds: 30),
          );
          await tester.pumpWidget(const SizedBox.shrink());
        }
        expect(resources.editors, isEmpty);
      }),
    );
  }
}
