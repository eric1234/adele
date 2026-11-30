@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:session_evaluator_backend/src/session_evaluation_summary.dart';
import 'package:session_evaluator_contract/session_evaluator_contract.dart';

import '../../../../../../app/test/support/prepared_evaluation_handoff.dart';
import '../../../../../../app/test/support/session_evaluator_fixture.dart';

void main() {
  final fixture = SessionEvaluatorFixture(
    repositoryRoot: Directory.current.parent.parent.parent.parent,
    interaction: false,
  );
  setUpAll(fixture.prepare);
  setUp(fixture.setUpCase);

  test('handoff rejects wrong route, service, configuration and Session '
      'without creating output or changing SQL', () async {
    final connection = backendConnection(
      fixture.runtime.plugins,
      evaluatorPlugin,
    );
    final before = inspectProject(fixture.source, projectSnapshot);
    for (final (configuration, service, method, code) in [
      (
        connection.defaultConfigurationContext,
        sessionEvaluationHandoffServiceId,
        sessionEvaluatorServiceCollectSessionId,
        'unknown_method',
      ),
      (
        connection.defaultConfigurationContext,
        sessionEvaluatorServiceId,
        sessionEvaluationHandoffServicePrepareSessionId,
        'unknown_method',
      ),
      (
        connection.defaultConfigurationContext,
        'dev.adele.test.unexposed',
        sessionEvaluationHandoffServicePrepareSessionId,
        'service_unavailable',
      ),
      (
        connection.configurationContext('unavailable'),
        sessionEvaluationHandoffServiceId,
        sessionEvaluationHandoffServicePrepareSessionId,
        'configuration_context_unavailable',
      ),
    ]) {
      final emitted = <Object?>[];
      await expectLater(
        connection
            .channelFor(configuration, service)
            .stream(method, {'sessionId': fixture.session.id.value})
            .forEach(emitted.add),
        throwsA(isA<AdeleRemoteFailure>().having((e) => e.code, 'code', code)),
      );
      expect(emitted, isEmpty);
    }
    final client = handoffClient(connection);
    for (final id in ['', ' ${fixture.session.id.value}', 'unknown-session']) {
      final emitted = <String>[];
      await expectLater(
        client.prepareSession(id).forEach(emitted.add),
        throwsA(isA<SessionEvidenceFailure>()),
      );
      expect(emitted, isEmpty);
    }
    expect(fixture.outputRoot.existsSync(), isFalse);
    expect(fixture.localState.listSync(), isEmpty);
    expect(inspectProject(fixture.source, projectSnapshot), before);
  });

  test(
    'invalid Session IDs retain their declared failure across AOT transport',
    () async {
      final before = inspectProject(fixture.source, projectSnapshot);
      final canonicalId = fixture.session.id.value;
      for (final sessionId in [
        '',
        ' \t\n',
        ' $canonicalId',
        '$canonicalId ',
        '\t$canonicalId',
        '$canonicalId\t',
        '\n$canonicalId',
        '$canonicalId\n',
      ]) {
        await expectLater(
          readSessionEvidence(fixture.evaluator, sessionId),
          throwsA(
            isA<SessionEvidenceFailure>().having(
              (failure) => failure.code,
              'code',
              'invalid_session',
            ),
          ),
        );
      }
      final document = await fixture.collect(fixture.session);
      expect(jsonMap(document['identity'])['session_id'], canonicalId);
      expect(inspectProject(fixture.source, projectSnapshot), before);
    },
  );

  group('prepared evaluation handoff', () {
    final handoffFixture = PreparedEvaluationHandoff(fixture);
    setUp(handoffFixture.setUpCase);

    testWidgets('accepted application shutdown cancels a real final-file write '
        'without late clipboard or completion feedback', (tester) async {
      late Directory root;
      late BackendWriteGate gate;
      await tester.runAsync(() async {
        root = await fixture.install(
          'application-shutdown',
          [evaluatorPlugin],
          browser: true,
          evaluatorArtifact: 'gated-evaluator',
        );
        gate = await BackendWriteGate.open(
          fixture.localState,
          file: 'README.md',
        );
      });
      addTearDown(gate.close);
      final native = await handoffFixture.mountApplication(
        tester,
        root,
        evaluatorInstalled: true,
      );
      try {
        await tester.runAsync(() async {
          await tester.tap(
            find.byKey(const ValueKey('command-palette-button')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Prepare Evaluation Handoff...'));
          await tester.pumpAndSettle();
          await gate.entered.future.timeout(const Duration(seconds: 20));
        });
        expect(handoffFixture.handoffs(), hasLength(1));
        expect(handoffFixture.clipboard, isEmpty);
        final command = handoffFixture.commands.resolve(
          exportSessionEvidenceCommandId,
        );
        late Completer<void> stopped;
        late Future<Object?> exiting;
        await tester.runAsync(() async {
          stopped = Completer<void>();
          final detach = handoffFixture.commands
              .resolve(showCommandPaletteCommandId)
              .binding
              .onRetire(stopped.complete);
          addTearDown(detach);
          exiting = tester.binding.handleRequestAppExit();
          await tester.pump();
          await stopped.future.timeout(const Duration(seconds: 10));
          expect(command.availability, isNot(CommandAvailability.enabled));
          await gate.release();
          await exiting.timeout(const Duration(seconds: 10));
        });
        await tester.pumpAndSettle();
        expect(native.plugins.state, ApplicationPluginState.closed);
        expect(handoffFixture.handoffs(), isEmpty);
        expect(handoffFixture.clipboard, isEmpty);
        handoffFixture.expectNoFeedback();
        expect(find.byType(AlertDialog), findsNothing);
      } finally {
        await handoffFixture.unmountApplication(tester);
      }
    });

    testWidgets('clipboard failure keeps a selectable safe README path, not '
        'success or private diagnostics', (tester) async {
      handoffFixture.clipboardFails = true;
      handoffFixture.window.presentSession(fixture.session);
      await handoffFixture.mount(tester);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      final handoff = handoffFixture.handoffs().single;
      handoffFixture.expectClipboardFailure(handoff);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no selected Session hides the prepared Command without '
        'collecting or opening dialogs', (tester) async {
      final before = inspectProject(fixture.source, projectSnapshot);
      await handoffFixture.mount(tester);
      final command = handoffFixture.commands.resolve(
        exportSessionEvidenceCommandId,
      );
      expect(command.availability, CommandAvailability.hidden);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      await handoffFixture.openPalette(tester);
      expect(find.text('Prepare Evaluation Handoff...'), findsNothing);
      handoffFixture.navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();

      expect(handoffFixture.picker.calls, 0);
      expect(handoffFixture.clipboard, isEmpty);
      expect(find.byType(AlertDialog), findsNothing);
      handoffFixture.expectNoFeedback();
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect(fixture.outputRoot.existsSync(), isFalse);
    });

    for (final outcome in ['success', 'publication failure']) {
      testWidgets('pending export $outcome refreshes the same searched palette '
          'row and permits another selection', (tester) async {
        final other = fixture.otherSession();
        late Map<String, Object?> expected;
        await tester.runAsync(() async {
          await fixture.chat.appendUserMessage(
            fixture.session.id.value,
            'ONLY-A',
          );
          await fixture.chat.appendUserMessage(other.id.value, 'ONLY-B');
          expected = await fixture.collect(fixture.session);
        });
        final before = inspectProject(fixture.source, projectSnapshot);
        final fresh = await handoffFixture.startGatedBackend(tester);
        late BackendWriteGate gate;
        await tester.runAsync(() async {
          gate = await BackendWriteGate.open(
            fixture.localState,
            file: 'README.md',
          );
        });
        addTearDown(gate.close);
        await handoffFixture.mount(tester, owner: fresh);
        final command = handoffFixture.commands.resolve(
          exportSessionEvidenceCommandId,
        );
        final availability = command.binding.value.availabilityChanges!;
        expect(availability.isBroadcast, isTrue);
        final changes = <CommandAvailability>[];
        final subscription = availability.listen(
          (_) => changes.add(command.availability),
        );
        addTearDown(subscription.cancel);

        await handoffFixture.openPalette(tester);
        await tester.tap(find.text('Prepare Evaluation Handoff...'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final selected = (await handoffFixture.paletteSelection)!;
          expect(selected.binding.isSameRegistration(command.binding), isTrue);
          handoffFixture.exporting = selected.invoke();
        });
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => gate.entered.future.timeout(const Duration(seconds: 20)),
        );
        expect(find.byType(AlertDialog), findsNothing);
        handoffFixture.window.presentSession(fresh.store.session(other.id)!);
        await handoffFixture.openPalette(tester);
        final search = find.byKey(const ValueKey('command-palette-search'));
        await tester.enterText(search, 'evaluation handoff');
        await tester.pumpAndSettle();
        final palette = tester.element(find.byType(CommandPalette));
        final row = find.widgetWithText(
          ListTile,
          'Prepare Evaluation Handoff...',
        );
        final rowElement = tester.element(row);
        final field = tester.widget<TextField>(search);
        final pendingRow = tester.widget<ListTile>(row);
        expect(pendingRow.enabled, isFalse);
        expect(pendingRow.onTap, isNull);
        expect(pendingRow.selected, isTrue);
        expect(find.text('Unavailable'), findsOneWidget);
        expect(changes, contains(CommandAvailability.disabled));
        await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
        expect(handoffFixture.picker.calls, 0);
        expect(handoffFixture.handoffs(), hasLength(1));
        expect(handoffFixture.clipboard, isEmpty);

        // No typing, navigation, or palette reopening after the pending row is
        // rendered: only the contribution's invalidation can refresh its state.
        await tester.runAsync(() => gate.release(fail: outcome != 'success'));
        await handoffFixture.finish(tester);
        expect(tester.element(find.byType(CommandPalette)), same(palette));
        expect(tester.element(row), same(rowElement));
        final refreshedField = tester.widget<TextField>(search);
        expect(refreshedField.controller, same(field.controller));
        expect(refreshedField.controller!.text, 'evaluation handoff');
        expect(refreshedField.focusNode, same(field.focusNode));
        expect(refreshedField.focusNode!.hasFocus, isTrue);
        final enabledRow = tester.widget<ListTile>(row);
        expect(enabledRow.key, pendingRow.key);
        expect(enabledRow.enabled, isTrue);
        expect(enabledRow.onTap, isNotNull);
        expect(enabledRow.selected, isTrue);
        expect(find.text('Unavailable'), findsNothing);
        expect(changes.last, CommandAvailability.enabled);
        expect(fresh.extensions.discover(commandContributions), hasLength(1));
        expect(
          handoffFixture.commands
              .resolve(exportSessionEvidenceCommandId)
              .binding
              .isSameRegistration(command.binding),
          isTrue,
        );
        expect(handoffFixture.window.context.snapshot.session!.id, other.id);
        if (outcome == 'success') {
          final handoff = handoffFixture.handoffs().single;
          final destination = handoffFixture.evidence(handoff);
          expect(
            destination.readAsBytesSync(),
            utf8.encode(jsonEncode(expected)),
          );
          expect(
            handoffFixture.summary(handoff)['session_id'],
            fixture.session.id.value,
          );
          expect(
            jsonMap(expected['identity'])['session_id'],
            fixture.session.id.value,
          );
          expect(destination.readAsStringSync(), isNot(contains('ONLY-B')));
          expect(
            handoffFixture.readme(handoff),
            contains(fixture.session.id.value),
          );
          expect(
            handoffFixture.readme(handoff),
            isNot(contains(other.id.value)),
          );
          handoffFixture.expectReady(handoff);
        } else {
          expect(handoffFixture.handoffs(), isEmpty);
          expect(handoffFixture.clipboard, isEmpty);
          expect(find.text(failureFeedback), findsOneWidget);
        }

        await tester.runAsync(gate.control.delete);
        await tester.tap(row);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final selected = (await handoffFixture.paletteSelection)!;
          expect(selected.binding.isSameRegistration(command.binding), isTrue);
          handoffFixture.exporting = selected.invoke();
        });
        await tester.pumpAndSettle();
        expect(find.byType(CommandPalette), findsNothing);
        await handoffFixture.finish(tester);
        expect(command.availability, CommandAvailability.enabled);
        expect(changes.last, CommandAvailability.enabled);
        expect(handoffFixture.picker.calls, 0);
        expect(inspectProject(fixture.source, projectSnapshot), before);
        expect(
          handoffFixture.handoffs(),
          hasLength(outcome == 'success' ? 2 : 1),
        );
        expect(
          handoffFixture.clipboard,
          hasLength(outcome == 'success' ? 2 : 1),
        );
        final latest = Directory(
          File(
            (handoffFixture.clipboard.last.arguments as Map)['text'] as String,
          ).parent.path,
        );
        expect(handoffFixture.summary(latest)['session_id'], other.id.value);
      });
    }

    testWidgets('captures A before awaiting; B and A reentry '
        'never redirect the export, and a fresh command captures B', (
      tester,
    ) async {
      final other = fixture.otherSession();
      late Map<String, Object?> expectedA;
      late Map<String, Object?> expectedB;
      await tester.runAsync(() async {
        await fixture.chat.appendUserMessage(
          fixture.session.id.value,
          'ONLY-A',
        );
        await fixture.chat.appendUserMessage(other.id.value, 'ONLY-B');
        expectedA = await fixture.collect(fixture.session);
        expectedB = await fixture.collect(other);
      });
      final before = inspectProject(fixture.source, projectSnapshot);
      final fresh = await handoffFixture.startGatedBackend(tester);
      late BackendWriteGate gate;
      await tester.runAsync(() async {
        gate = await BackendWriteGate.open(
          fixture.localState,
          file: 'README.md',
        );
      });
      addTearDown(gate.close);
      final firstRevision = handoffFixture.window.context.snapshot.revision;
      await handoffFixture.mount(tester, owner: fresh);
      await handoffFixture.invoke(tester);
      await tester.runAsync(
        () => gate.entered.future.timeout(const Duration(seconds: 20)),
      );
      handoffFixture.window.presentSession(fresh.store.session(other.id)!);
      expect(handoffFixture.clipboard, isEmpty);
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.disabled,
      );
      handoffFixture.window.presentSession(
        fresh.store.session(fixture.session.id)!,
      );
      expect(
        handoffFixture.window.context.snapshot.revision,
        firstRevision + 2,
      );
      await tester.runAsync(() => gate.release());
      await handoffFixture.finish(tester);
      final firstHandoff = handoffFixture.handoffs().single;
      final first = handoffFixture.evidence(firstHandoff);
      expect(first.readAsBytesSync(), utf8.encode(jsonEncode(expectedA)));
      final firstSummary = handoffFixture.summary(firstHandoff);
      expect(firstSummary['session_id'], fixture.session.id.value);
      final firstReadme = handoffFixture.readme(firstHandoff);
      expect(firstReadme, contains(fixture.session.id.value));
      expect(firstReadme, isNot(contains(other.id.value)));

      await tester.runAsync(gate.control.delete);
      handoffFixture.window.presentSession(fresh.store.session(other.id)!);
      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).removeCurrentSnackBar();
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      final directories = handoffFixture.handoffs();
      expect(directories, hasLength(2));
      final secondHandoff = directories.singleWhere(
        (entry) => entry.path != firstHandoff.path,
      );
      final second = handoffFixture.evidence(secondHandoff);
      expect(second.readAsBytesSync(), utf8.encode(jsonEncode(expectedB)));
      expect(
        handoffFixture.summary(secondHandoff)['session_id'],
        other.id.value,
      );
      expect(handoffFixture.readme(secondHandoff), contains(other.id.value));
      expect(
        handoffFixture.readme(secondHandoff),
        isNot(contains(fixture.session.id.value)),
      );
      expect(first.readAsBytesSync(), utf8.encode(jsonEncode(expectedA)));
      expect(handoffFixture.summary(firstHandoff), firstSummary);
      expect(handoffFixture.readme(firstHandoff), firstReadme);
      handoffFixture.expectReady(secondHandoff);
      expect(handoffFixture.picker.calls, 0);
      expect(inspectProject(fixture.source, projectSnapshot), before);
    });

    testWidgets('collection failure creates no evaluation directory and '
        'shows only safe feedback', (tester) async {
      await tester.runAsync(() async {
        await fixture.chat.appendUserMessage(
          fixture.session.id.value,
          'Retained before damage.',
        );
        final run = await fixture.createRun(
          fixture.session,
          'native-failure-run',
          EvidenceModel('Answer'),
        );
        await run.start();
      });
      inspectProject(
        fixture.source,
        (database) => database.execute(
          "UPDATE adele_execution_model_invocations "
          "SET usage_provider_details_json = 'private-invalid-json'",
        ),
        write: true,
      );
      final before = inspectProject(fixture.source, projectSnapshot);
      handoffFixture.window.presentSession(fixture.session);
      await handoffFixture.mount(tester);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      expect(fixture.outputRoot.existsSync(), isFalse);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect(find.text(failureFeedback), findsOneWidget);
      expect(find.text(successFeedback), findsNothing);
      expect(find.textContaining('private-invalid-json'), findsNothing);
      expect(find.textContaining('SessionEvidenceFailure'), findsNothing);
      expect(handoffFixture.clipboard, isEmpty);
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.enabled,
      );
    });

    testWidgets('summary generation failure after valid collection creates '
        'no handoff and reports only safe feedback', (tester) async {
      await tester.runAsync(() async {
        await fixture.chat.appendUserMessage(
          fixture.session.id.value,
          'Valid large counters.',
        );
        final run = await fixture.createRun(
          fixture.session,
          'native-summary-failure-run',
          EvidenceModel('Answer', withTools: true),
        );
        await run.start();
        inspectProject(
          fixture.source,
          (database) => database.execute(
            'UPDATE adele_execution_model_invocations '
            'SET input_tokens = 9223372036854775807, usage_present = 1, '
            "usage_provider_details_json = '{}'",
          ),
          write: true,
        );
        final document = await fixture.collect(fixture.session);
        final runEvidence = jsonMap(
          jsonMaps(document['runs']).single['evidence'],
        );
        expect(jsonMaps(runEvidence['model_invocations']), hasLength(2));
        expect(() => summarizeSessionEvidence(document), throwsFormatException);
      });
      final before = inspectProject(fixture.source, projectSnapshot);
      handoffFixture.window.presentSession(fixture.session);
      await handoffFixture.mount(tester);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      expect(fixture.outputRoot.existsSync(), isFalse);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect(find.text(failureFeedback), findsOneWidget);
      expect(find.text(successFeedback), findsNothing);
      expect(find.textContaining('integer range'), findsNothing);
      expect(handoffFixture.clipboard, isEmpty);
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.enabled,
      );
    });

    testWidgets('write failure preserves an existing output-root file and '
        'reports failure without exposing its path', (tester) async {
      await tester.runAsync(() async {
        await fixture.chat.appendUserMessage(
          fixture.session.id.value,
          'Valid retained evidence.',
        );
        expect(
          jsonMap(
            (await fixture.collect(fixture.session))['coverage'],
          )['status'],
          'partial',
        );
      });
      final before = inspectProject(fixture.source, projectSnapshot);
      final existing = File(fixture.outputRoot.path)
        ..writeAsStringSync('existing output-root file');
      handoffFixture.window.presentSession(fixture.session);
      await handoffFixture.mount(tester);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      expect(existing.readAsStringSync(), 'existing output-root file');
      expect(fixture.outputRoot.parent.listSync(), hasLength(1));
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect(find.text(failureFeedback), findsOneWidget);
      expect(find.text(successFeedback), findsNothing);
      expect(find.textContaining(fixture.outputRoot.path), findsNothing);
      expect(find.textContaining('FileSystemException'), findsNothing);
      expect(handoffFixture.clipboard, isEmpty);
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.enabled,
      );
    });

    for (final file in ['evidence.json', 'README.md']) {
      for (final retirement in ['frontend', 'shutdown', 'backend']) {
        testWidgets('closing $retirement after a real backend $file write '
            'fences publication and cleans the unpublished handoff', (
          tester,
        ) async {
          final before = inspectProject(fixture.source, projectSnapshot);
          final fresh = await handoffFixture.startGatedBackend(tester);
          late BackendWriteGate gate;
          await tester.runAsync(() async {
            gate = await BackendWriteGate.open(fixture.localState, file: file);
          });
          await handoffFixture.mount(tester, owner: fresh);
          addTearDown(gate.close);
          final command = handoffFixture.commands.resolve(
            exportSessionEvidenceCommandId,
          );
          final signals = <String>[];
          final subscription = command.binding.value.availabilityChanges!
              .listen(
                (_) => signals.add('changed'),
                onDone: () => signals.add('closed'),
              );
          addTearDown(subscription.cancel);
          await handoffFixture.invoke(tester);
          await tester.runAsync(
            () => gate.entered.future.timeout(const Duration(seconds: 20)),
          );
          expect(tester.takeException(), isNull);
          expect(gate.entered.isCompleted, isTrue);
          final directory = fixture.outputRoot.listSync().single as Directory;
          late Completer<void> deleted;
          await tester.runAsync(() async {
            deleted = Completer<void>();
            final deletion = fixture.outputRoot
                .watch(events: FileSystemEvent.delete)
                .listen((event) {
                  if (event.path == directory.path && !deleted.isCompleted) {
                    deleted.complete();
                  }
                });
            addTearDown(deletion.cancel);
          });
          expect(File('${directory.path}/$file').lengthSync(), greaterThan(0));
          expect(
            directory.listSync().map((entry) => entry.uri.pathSegments.last),
            unorderedEquals([
              'evidence.json',
              if (file == 'README.md') ...['summary.json', 'README.md'],
            ]),
          );
          expect(signals, ['changed']);
          expect(find.text(successFeedback), findsNothing);
          expect(command.availability, CommandAvailability.disabled);
          expect(handoffFixture.clipboard, isEmpty);
          await expectLater(
            command.invoke(),
            throwsA(isA<CommandUnavailable>()),
          );
          late Future<void> closing;
          await tester.runAsync(() async {
            switch (retirement) {
              case 'shutdown':
                handoffFixture.frontends.stopStarting();
                closing = Future<void>.value();
              case 'frontend':
                closing = handoffFixture.frontends.generations.single.close();
              case 'backend':
                closing = fresh.plugins.close();
            }
          });
          await tester.pumpAndSettle();
          expect(gate.released, isFalse);
          expect(command.availability, isNot(CommandAvailability.enabled));
          await expectLater(
            command.invoke(),
            throwsA(
              anyOf(isA<StaleExtensionBinding>(), isA<CommandUnavailable>()),
            ),
          );
          if (retirement != 'backend') {
            // Local Command retirement starts cancellation, but its settlement
            // is not backend receipt. Order that receipt through the same
            // transport before releasing the independent TCP write gate.
            await tester.runAsync(
              () => readSessionEvidence(
                evaluatorClient(
                  backendConnection(fresh.plugins, evaluatorPlugin),
                ),
                fixture.session.id.value,
              ),
            );
          }
          await tester.runAsync(() => gate.release());
          await handoffFixture.finish(tester, retired: true);
          await tester.runAsync(
            () => closing.timeout(const Duration(seconds: 10)),
          );
          // Observe real child cleanup, without backend shutdown masking a lost
          // cancellation from frontend retirement or its stopStarting fence.
          await tester.runAsync(
            () => deleted.future.timeout(const Duration(seconds: 10)),
          );
          if (retirement != 'backend') {
            expect(
              fresh.plugins.backends.single.state,
              InstalledBackendState.active,
            );
            expect(
              backendConnection(fresh.plugins, evaluatorPlugin).isClosed,
              isFalse,
            );
            await tester.runAsync(
              () => readSessionEvidence(
                evaluatorClient(
                  backendConnection(fresh.plugins, evaluatorPlugin),
                ),
                fixture.session.id.value,
              ),
            );
          }
          expect(handoffFixture.handoffs(), isEmpty);
          expect(inspectProject(fixture.source, projectSnapshot), before);
          expect(handoffFixture.picker.calls, 0);
          expect(handoffFixture.clipboard, isEmpty);
          handoffFixture.expectNoFeedback();
          if (retirement != 'backend') {
            await tester.runAsync(() async {
              await gate.control.delete();
              final completion = StreamIterator(
                handoffClient(
                  backendConnection(fresh.plugins, evaluatorPlugin),
                ).prepareSession(fixture.session.id.value),
              );
              try {
                final path = await readSessionEvaluationHandoff(completion);
                expect(
                  File(path).parent.path,
                  handoffFixture.handoffs().single.path,
                );
              } finally {
                await completion.cancel();
              }
            });
            expect(handoffFixture.clipboard, isEmpty);
          }
        });
      }
    }

    testWidgets('context loss alone suppresses remote completion feedback '
        'without pretending to roll back backend effects', (tester) async {
      final fresh = await handoffFixture.startGatedBackend(tester);
      final before = inspectProject(fixture.source, projectSnapshot);
      late BackendWriteGate gate;
      await tester.runAsync(() async {
        gate = await BackendWriteGate.open(
          fixture.localState,
          file: 'README.md',
        );
      });
      await handoffFixture.mount(tester, owner: fresh);
      addTearDown(gate.close);
      await handoffFixture.invoke(tester);
      await tester.runAsync(
        () => gate.entered.future.timeout(const Duration(seconds: 20)),
      );
      handoffFixture.window.close();
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.hidden,
      );
      await tester.runAsync(() => gate.release());
      await handoffFixture.finish(tester, retired: true);
      handoffFixture.expectNoFeedback();
      expect(handoffFixture.clipboard, isEmpty);
      expect(handoffFixture.handoffs(), hasLength(1));
      expect(inspectProject(fixture.source, projectSnapshot), before);
    });

    testWidgets('real backend cancellation drains the write, rejects duplicate '
        'service admission and permits a fresh handoff', (tester) async {
      final fresh = await handoffFixture.startGatedBackend(tester);
      final before = inspectProject(fixture.source, projectSnapshot);
      await tester.runAsync(() async {
        final gate = await BackendWriteGate.open(fixture.localState);
        final connection = backendConnection(fresh.plugins, evaluatorPlugin);
        final client = handoffClient(connection);
        final emitted = <String>[];
        final errors = <Object>[];
        final subscription = client
            .prepareSession(fixture.session.id.value)
            .listen(emitted.add, onError: errors.add);
        addTearDown(() async {
          await gate.close();
          await subscription.cancel();
        });
        await gate.entered.future.timeout(const Duration(seconds: 20));
        final duplicate = <String>[];
        await expectLater(
          client
              .prepareSession(fixture.session.id.value)
              .forEach(duplicate.add),
          throwsA(
            isA<SessionEvidenceFailure>().having(
              (failure) => failure.code,
              'code',
              'handoff_unavailable',
            ),
          ),
        );
        expect(duplicate, isEmpty);
        expect(fixture.outputRoot.listSync(), hasLength(1));
        var cancelled = false;
        final cancelling = subscription.cancel().then((_) => cancelled = true);
        // A separate generated request is a transport barrier, not a timer.
        await readSessionEvidence(
          evaluatorClient(connection),
          fixture.session.id.value,
        );
        expect(cancelled, isFalse);
        expect(emitted, isEmpty);
        await gate.release();
        await cancelling.timeout(const Duration(seconds: 20));
        expect(errors, isEmpty);
        expect(emitted, isEmpty);
        expect(fixture.outputRoot.listSync(), isEmpty);
        await gate.control.delete();
        final completion = StreamIterator(
          client.prepareSession(fixture.session.id.value),
        );
        try {
          final path = await readSessionEvaluationHandoff(completion);
          expect(File(path).isAbsolute, isTrue);
          expect(File(path).uri.pathSegments.last, 'README.md');
          expect(File(path).parent.path, handoffFixture.handoffs().single.path);
        } finally {
          await completion.cancel();
        }
      });
      expect(inspectProject(fixture.source, projectSnapshot), before);
    });

    testWidgets('real backend final-file failure removes complete unpublished '
        'files and publishes only safe desktop feedback', (tester) async {
      final fresh = await handoffFixture.startGatedBackend(tester);
      final before = inspectProject(fixture.source, projectSnapshot);
      late BackendWriteGate gate;
      await tester.runAsync(() async {
        gate = await BackendWriteGate.open(
          fixture.localState,
          file: 'README.md',
        );
      });
      await handoffFixture.mount(tester, owner: fresh);
      addTearDown(gate.close);
      await handoffFixture.invoke(tester);
      await tester.runAsync(
        () => gate.entered.future.timeout(const Duration(seconds: 20)),
      );
      expect(handoffFixture.handoffs(), hasLength(1));
      handoffFixture.expectNoFeedback();
      await tester.runAsync(() => gate.release(fail: true));
      await handoffFixture.finish(tester);
      expect(handoffFixture.handoffs(), isEmpty);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect(find.text(failureFeedback), findsOneWidget);
      expect(find.text(successFeedback), findsNothing);
      expect(find.textContaining('Injected backend'), findsNothing);
      expect(find.textContaining(fixture.outputRoot.path), findsNothing);
      expect(handoffFixture.clipboard, isEmpty);
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .availability,
        CommandAvailability.enabled,
      );
    });

    testWidgets('invalid evaluator frontend leaves its real backend services '
        'callable without an evaluator Command', (tester) async {
      final fresh = await handoffFixture.reopenRuntime(tester);
      final before = inspectProject(fixture.source, projectSnapshot);
      await tester.runAsync(() async {
        final expected = await fixture.collect(fixture.session);
        final root = await fixture.install('invalid-frontend', [
          evaluatorPlugin,
        ]);
        await File(
          '${root.path}/$evaluatorPlugin/frontend.evc',
        ).writeAsBytes([0]);
        await fixture.start(fresh.plugins, root);
        final frontend = ApplicationFrontendBootstrap(
          extensions: fresh.extensions,
          backends: fresh.plugins,
          sessionContext: handoffFixture.window.context,
          loadSettings: fresh.plugins.settingsForCatalog,
        );
        addTearDown(frontend.close);
        await frontend.start(fresh.plugins.catalog!);
        expect(
          frontend.generations.single.state,
          InstalledFrontendState.failed,
        );
        expect(frontend.generations.single.registrations, isEmpty);
        expect(CommandResolver(fresh.extensions).discover(), isEmpty);
        final backend = backendConnection(fresh.plugins, evaluatorPlugin);
        expect(
          await readSessionEvidence(
            evaluatorClient(backend),
            fixture.session.id.value,
          ),
          expected,
        );
        final completion = StreamIterator(
          handoffClient(backend).prepareSession(fixture.session.id.value),
        );
        try {
          final path = await readSessionEvaluationHandoff(completion);
          final handoff = handoffFixture.handoffs().single;
          expect(path, '${handoff.absolute.path}/README.md');
          expect(
            handoffFixture.evidence(handoff).readAsBytesSync(),
            utf8.encode(jsonEncode(expected)),
          );
        } finally {
          await completion.cancel();
        }
        expect(backend.isClosed, isFalse);
      });
      expect(handoffFixture.clipboard, isEmpty);
      expect(handoffFixture.picker.calls, 0);
      expect(inspectProject(fixture.source, projectSnapshot), before);
    });

    for (final failed in [false, true]) {
      testWidgets('${failed ? 'failed' : 'absent'} evaluator backend leaves '
          'the prepared frontend Command disabled with a canonical Session', (
        tester,
      ) async {
        final fresh = await handoffFixture.reopenRuntime(tester);
        await tester.runAsync(() async {
          final root = await fixture.install(
            'backend-${failed ? 'failed' : 'absent'}',
            [chatPlugin, evaluatorPlugin],
            evaluatorFrontendOnly: !failed,
          );
          if (failed) {
            await File(
              '${root.path}/$evaluatorPlugin/backend.aot',
            ).writeAsString('invalid evaluator artifact');
          }
          fresh.plugins.configureSettingsLoader(
            (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
          );
          await fresh.plugins.start(
            installationRoot: root.path,
            dartaotruntimeExecutable: fixture.aotRuntime,
            hostArtifactPath: fixture.hostArtifact.path,
          );
          expect(fresh.plugins.state, ApplicationPluginState.ready);
          if (failed) {
            expect(
              fresh.plugins.backends
                  .singleWhere(
                    (backend) =>
                        backend.installation.metadata.id.value ==
                        evaluatorPlugin,
                  )
                  .state,
              InstalledBackendState.failed,
            );
          } else {
            expect(fresh.plugins.backends, hasLength(1));
          }
          expect(
            backendConnection(fresh.plugins, chatPlugin).isClosed,
            isFalse,
          );
        });
        await handoffFixture.mount(tester, owner: fresh);
        await handoffFixture.openPalette(tester);
        await tester.pumpAndSettle();
        expect(fresh.extensions.discover(commandContributions), hasLength(1));
        final command = handoffFixture.commands.resolve(
          exportSessionEvidenceCommandId,
        );
        expect(command.availability, CommandAvailability.disabled);
        await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
        expect(find.byType(CommandPalette), findsOneWidget);
        expect(
          tester
              .widget<ListTile>(
                find.widgetWithText(ListTile, 'Prepare Evaluation Handoff...'),
              )
              .enabled,
          isFalse,
        );
        expect(handoffFixture.picker.calls, 0);
        expect(handoffFixture.clipboard, isEmpty);
        expect(fixture.outputRoot.existsSync(), isFalse);
        handoffFixture.expectNoFeedback();
        expect(tester.takeException(), isNull);
      });
    }
  });
}
