@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../../app/test/support/normal_product_chat.dart' as chat;
import '../../../../../../app/test/support/prepared_normal_product.dart'
    as normal;
import 'prepared_draft_navigation.dart';

const _chatPluginId = normal.chatPluginId;
const _session = normal.currentSession;
const _pumpUntil = normal.pumpUntil;
const _tap = normal.tap;
const _composer = normal.composer;
const _breadcrumb = normal.breadcrumb;
const _composerState = chat.composerState;
const _composerMarkdown = chat.composerMarkdown;
const _plainMarkdown = chat.plainMarkdown;
const _enterComposer = chat.enterComposer;
const _rethrowEndpointFailure = chat.rethrowEndpointFailure;

void main() {
  final prepared = PreparedDraftNavigation(
    Directory.current.parent.parent.parent.parent,
  );
  setUpAll(prepared.prepare);

  for (final rejectLatest in [false, true]) {
    testWidgets(
      'prepared Chat navigation ${rejectLatest ? 'retains the Session after draft failure and retries' : 'awaits the latest draft before leaving'}',
      (tester) => tester.runAsync(() async {
        await tester.binding.setSurfaceSize(const Size(1400, 1100));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final fixture = await normal.NormalProductFixture.create();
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
            expect(
              request.uri.path,
              '/draft',
              reason: 'Navigation must not invoke the model.',
            );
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
        final model = await fixture.prepareOpenAiModel(
          prepared.root,
          server,
          attachCredential: false,
        );
        await fixture.launch(
          tester,
          prepared,
          modelPreference: model,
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
        expect(
          find.ancestor(
            of: find.byType(MainContentHost),
            matching: find.byWidgetPredicate(
              (w) => w is IgnorePointer && w.ignoring,
            ),
          ),
          findsWidgets,
        );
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
}
