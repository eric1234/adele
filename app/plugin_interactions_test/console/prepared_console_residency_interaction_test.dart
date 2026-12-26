import 'dart:io';

import 'package:adele_desktop/terminal/environment_terminal_owner.dart';
import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:xterm2/xterm.dart';

import '../../test/support/prepared_command_reader.dart';
import '../../test/support/prepared_console_fixture.dart';
import '../../test/support/prepared_terminal_installation.dart';

void main() {
  final repositoryRoot = Directory.current.parent;
  late Directory temporary;
  late PreparedPluginCatalog catalog;
  late PreparedCommandOutput command;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('prepared-console-');
    catalog = await prepareTerminalInstallation(
      repositoryRoot: repositoryRoot,
      temporary: temporary,
    );
    command = await PreparedCommandOutput.prepare(
      repositoryRoot: repositoryRoot,
      temporary: temporary,
    );
  });
  tearDownAll(() => temporary.delete(recursive: true));

  late PreparedConsoleFixture fixture;
  setUp(() async {
    fixture = PreparedConsoleFixture();
    await fixture.frontends.start(catalog);
    await nextEventTurn();
  });
  tearDown(() => fixture.close());

  testWidgets(
    'stock Session teardown denies reentrant resident admission and restores fresh history',
    (tester) => tester.runAsync(() async {
      final eligibility = {
        for (final key in ['a', 'b']) key: ReaderEligibility(),
      };
      final host = await command.startReader(
        tester,
        fixture,
        eligibility: eligibility,
      );
      try {
        await fixture.createTerminal();
        final terminalTab = fixture.controller.selectedTab!;
        final terminal = fixture.owners.single;
        await host.control(
          'append',
          text: List.generate(260, (i) => 'checkpoint-$i\r\n').join(),
        );
        final a = await host.open('a');
        await host.mount();
        await host.until(() => host.hasText(a, 'Following output'), 'A ready');
        final b = await host.open('b');
        await host.until(() => host.hasText(b, 'Following output'), 'B ready');
        await tester.tap(find.widgetWithText(TextButton, 'Output a'));
        await tester.pump();
        await tester.pump();
        final residents = fixture.controller.residentPresentations;
        final accessA = residents.singleWhere((r) => r.tab == a).access;
        final accessB = residents.singleWhere((r) => r.tab == b).access;
        final interactionA = accessA.interaction!;
        final engineA = host.view(a).terminal.buffer.terminal as Terminal;
        final engineB = host.view(b).terminal.buffer.terminal as Terminal;
        final frozenA = terminalText(engineA);
        final frozenB = terminalText(engineB);
        final workbench = tester.state(find.byType(WorkbenchConsole));
        final navigator = tester.state(find.byType(Navigator));
        final materialApp = tester.state(find.byType(MaterialApp));
        final initialReadsB = host.cursors('b');
        final highWater = host.stats['highWater']! as int;
        final revocations = <ConsolePresentationAccess, int>{
          accessA: 0,
          accessB: 0,
        };
        final attempts =
            <(Widget?, List<ConsoleResidentPresentation>, List<int>)>[];
        for (final access in [accessA, accessB]) {
          access.changes.addListener(() {
            if (!access.isActive) {
              revocations[access] = revocations[access]! + 1;
            }
            // Query from the real synchronous teardown callback, not from an
            // assertion after the admission fence has legitimately reopened.
            attempts.add((
              fixture.controller.selectedPresentation,
              fixture.controller.residentPresentations,
              [for (final value in eligibility.values) value.presentations],
            ));
          });
        }
        await host.control('hold', invocation: 'a');
        await host.control('append', text: 'held-at-departure\r\n');
        await host.until(
          () =>
              host.activeReads('a') == 1 &&
              host.hasText(b, 'Following output (catching up)'),
          'A held with B admitted behind the serial generated dispatcher',
        );
        expect(host.activeReads('b'), 0);
        expect(host.cursors('b'), initialReadsB);
        final readsA = host.cursors('a');
        final queued = host.control('append', text: 'queued-at-departure\r\n');
        final scroll = host.view(a).scrollController!;
        expect(scroll.offset, greaterThan(120));
        scroll.position.pointerScroll(-100);
        final frozenOffset = scroll.offset;
        // No frame/eval turn may save the native checkpoint before departure.
        fixture.controller.setSession(fixture.sessionB);
        expect(attempts, isNotEmpty);
        for (final (selected, admitted, factories) in attempts) {
          expect(selected, isNull);
          expect(admitted, isEmpty);
          expect(factories, [1, 1]);
        }
        expect(revocations.values, [1, 1]);
        expect(accessA.isActive, isFalse);
        expect(accessB.isActive, isFalse);
        expect(interactionA.isActive, isFalse);
        expect(eligibility.values.map((value) => value.releases), [0, 0]);
        expect(fixture.provider.closes, isEmpty);
        await queued;
        await host.control('release', invocation: 'a');
        await host.until(
          () =>
              host.activeReads('a') == 0 &&
              host.activeReads('b') == 0 &&
              host.cursors('b').length == initialReadsB.length + 1 &&
              (host.stats['observers']! as List).isEmpty,
          'both watches detach and admitted held/queued reads settle inertly',
        );
        expect(host.cursors('a'), readsA);
        expect(host.cursors('b'), [...initialReadsB, highWater]);
        final readsB = host.cursors('b');
        expect(terminalText(engineA), frozenA);
        expect(terminalText(engineB), frozenB);
        expect([host.watches('a'), host.watches('b')], [1, 1]);
        expect(eligibility.values.map((value) => value.presentations), [1, 1]);
        expect(fixture.controller.visible, isFalse);
        expect(find.byType(TerminalView, skipOffstage: false), findsNothing);
        expect(fixture.controller.eligibleTabs, [same(terminalTab)]);
        expect(fixture.owners.single, same(terminal));
        expect(terminal.state, EnvironmentTerminalState.running);

        fixture.controller.setVisible(true);
        await tester.pump();
        expect(find.byType(TerminalView, skipOffstage: false), findsOneWidget);
        expect(fixture.controller.selectedTab, same(terminalTab));
        expect(terminal.state, EnvironmentTerminalState.running);
        expect(tester.state(find.byType(WorkbenchConsole)), same(workbench));
        expect(tester.state(find.byType(Navigator)), same(navigator));
        expect(tester.state(find.byType(MaterialApp)), same(materialApp));
        fixture.provider.output('resource-1', 'unrelated-terminal-still-live');
        await host.control('append', text: 'capture-after-departure\r\n');
        await host.until(
          () => terminalText(
            tester.widget<TerminalView>(find.byType(TerminalView)).terminal,
          ).contains('unrelated-terminal-still-live'),
          'unrelated Terminal remains live while output capture advances',
        );
        expect(host.stats['highWater'], greaterThan(highWater));
        expect(host.stats['observers'], isEmpty);
        expect(host.cursors('a'), readsA);
        expect(host.cursors('b'), readsB);
        expect(terminalText(engineA), frozenA);
        expect(terminalText(engineB), frozenB);
        expect(revocations.values, [1, 1]);

        fixture.controller.setSession(fixture.sessionA);
        await tester.pump();
        await host.until(
          () => host.hasText(a, 'Reading history') && host.painted(a),
          'normal return reconstructs the retained same-turn checkpoint',
        );
        final fresh = fixture.controller.residentPresentations.single;
        expect(fresh.tab, same(a));
        expect(fresh.access, isNot(same(accessA)));
        expect(fresh.access.isActive, isTrue);
        expect(fresh.access.interaction!.isActive, isTrue);
        expect(accessA.isActive, isFalse);
        expect(accessB.isActive, isFalse);
        expect(interactionA.isActive, isFalse);
        expect(host.view(a).terminal.buffer.terminal, isNot(same(engineA)));
        expect(terminalText(host.view(a).terminal), frozenA);
        expect(
          host.view(a).scrollController!.offset,
          closeTo(frozenOffset, .01),
        );
        expect(eligibility.values.map((value) => value.presentations), [2, 1]);
        expect([host.watches('a'), host.watches('b')], [2, 1]);
        expect(host.cursors('a').where((cursor) => cursor == 0), hasLength(2));
        expect(host.cursors('b'), readsB);
        await tester.tap(find.byTooltip('Follow output'));
        await host.until(
          () =>
              host.hasText(a, 'Following output') &&
              terminalText(
                host.view(a).terminal,
              ).contains('capture-after-departure'),
          'fresh reader follows history captured without a presentation',
        );
        expect(host.stats['observers'], ['a']);
        expect(revocations.values, [1, 1]);
        expect(eligibility.values.map((value) => value.releases), [0, 0]);
        expect(
          eligibility.values.every((value) => value.registration.isActive),
          isTrue,
        );
        expect(fixture.owners.single, same(terminal));
        expect(terminal.state, EnvironmentTerminalState.running);
        expect(fixture.provider.requests, hasLength(1));
        expect(fixture.provider.closes, isEmpty);
        expect(tester.state(find.byType(WorkbenchConsole)), same(workbench));
        expect(tester.state(find.byType(Navigator)), same(navigator));
      } finally {
        await host.control('release', invocation: 'a');
        await host.unmount();
      }
    }),
  );

  testWidgets(
    'stock hidden residents retire with their exact backend without closing Terminal',
    (tester) => tester.runAsync(() async {
      final host = await command.startReader(tester, fixture);
      await host.control('append', text: 'owned-before-retirement\r\n');
      final a = await host.open('a');
      await host.mount();
      await host.until(
        () => host.hasText(a, 'Following output'),
        'A ready before retirement',
      );
      final staleBeginning = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Beginning'))
          .onPressed!;
      final b = await host.open('b');
      await host.until(
        () => host.hasText(b, 'Following output'),
        'B ready before retirement',
      );
      await fixture.createTerminal();
      await tester.pump();
      await tester.pump();
      final terminal = fixture.owners.single;
      expect(fixture.controller.residentPresentations, hasLength(3));
      await host.backends.close();
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Frontend unavailable.', skipOffstage: false),
        findsNWidgets(2),
      );
      expect(find.byType(TerminalView, skipOffstage: false), findsOneWidget);
      expect(fixture.owners.single, same(terminal));
      expect(terminal.state, EnvironmentTerminalState.running);
      expect(fixture.provider.closes, isEmpty);
      staleBeginning();
      fixture.controller.select(a);
      await tester.pump();
      expect(find.text('Frontend unavailable.'), findsOneWidget);
      expect(find.byType(TerminalView), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 3));
    }),
  );
}
