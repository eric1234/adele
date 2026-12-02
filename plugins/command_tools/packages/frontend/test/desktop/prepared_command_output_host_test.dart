import 'dart:io';

import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm2/xterm.dart';

import '../../../../../../app/test/support/prepared_command_reader.dart';
import '../../../../../../app/test/support/prepared_console_fixture.dart';

void main() {
  final repositoryRoot = Directory.current.parent.parent.parent.parent;
  late Directory temporary;
  late PreparedCommandOutput command;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('prepared-console-');
    command = await PreparedCommandOutput.prepare(
      repositoryRoot: repositoryRoot,
      temporary: temporary,
    );
  });
  tearDownAll(() => temporary.delete(recursive: true));

  late PreparedConsoleFixture fixture;
  setUp(() async {
    fixture = PreparedConsoleFixture();
    await nextEventTurn();
  });
  tearDown(() => fixture.close());

  testWidgets(
    'stock warm tabs keep native parser, watch and forward cursors while hidden',
    (tester) => tester.runAsync(() async {
      final host = await command.startReader(tester, fixture);
      final prefix =
          '${List.generate(600, (i) => 'row-${i.toString().padLeft(3, '0')}:'.padRight(78, '.')).join('\r\n')}\r\nprogress\rOK\x1b[K\r\n\x1b[3';
      await host.control('append', text: prefix);
      final a = await host.open('a');
      await host.mount();
      await host.until(
        () => host.hasText(a, 'Following output'),
        'A initial replay',
      );
      final engine = host.view(a).terminal.buffer.terminal as Terminal;
      final element = tester.state(host.findView(a));
      final presentation = fixture.controller.selectedPresentation;
      final reads = host.cursors('a');
      final highWater = host.stats['highWater'];
      expect(reads.length, greaterThan(2));
      expect(terminalText(engine), contains('row-599'));
      expect(terminalText(engine), isNot(contains('row-000')));
      expect(engine.buffer.height, lessThanOrEqualTo(200));
      final b = await host.open('b');
      await host.until(
        () => host.hasText(b, 'Following output'),
        'B initial replay',
      );
      expect(find.byType(TerminalView), findsOneWidget);
      expect(find.byType(TerminalView, skipOffstage: false), findsNWidgets(2));
      final suffix =
          '1;1mred\x1b[0m \u03bb\u754c \u{1f600}\r\npartial-\x1b]2;hidden';
      await host.control('append', text: suffix);
      await host.until(
        () =>
            terminalText(engine).contains('partial-') &&
            host.cursors('a').length == reads.length + 1,
        'hidden A consumes only its new suffix',
      );
      expect(host.cursors('a'), [...reads, highWater]);
      expect(host.watches('a'), 1);
      expect(host.watches('b'), 1);
      final hiddenOffset = host.view(a).scrollController!.offset;
      await tester.tap(find.widgetWithText(TextButton, 'Output a'));
      await tester.pump();
      expect(fixture.controller.selectedPresentation, same(presentation));
      expect(host.view(a).terminal.buffer.terminal, same(engine));
      expect(tester.state(host.findView(a)), same(element));
      expect(host.painted(a), true);
      expect(host.view(a).scrollController!.offset, closeTo(hiddenOffset, .01));
      expect(host.hasText(a, 'Replaying output...'), false);
      await host.control('append', text: ' title\x1b\\-done');
      await host.until(
        () => terminalText(engine).contains('partial--done'),
        'split OSC resumes across warm selection',
      );
      final reference = Terminal(maxLines: 200)..resize(80, 20);
      reference.write('$prefix$suffix title\x1b\\-done');
      expect(terminalText(engine), terminalText(reference));
      final redLine = engine.buffer.lines.length - 2;
      expect(
        engine.buffer.lines[redLine].getForeground(0) & CellColor.valueMask,
        1,
      );
      expect(
        engine.buffer.lines[redLine].getAttributes(0) & CellAttr.bold,
        isNonZero,
      );
      expect(host.cursors('a').where((cursor) => cursor == 0), [0]);
      expect(host.stats['maximumPageChunks'], 4);
      expect(host.stats['maximumPageUnits'], lessThanOrEqualTo(16384));
      expect((host.stats['maximumReads']! as Map)['a'], 1);
      expect(fixture.provider.requests, isEmpty);
      await host.unmount();
    }),
  );

  testWidgets(
    'stock warm switch during held initial replay keeps one finite reveal target',
    (tester) => tester.runAsync(() async {
      final host = await command.startReader(tester, fixture);
      await host.control(
        'append',
        text: List.generate(260, (i) => 'initial-$i\r\n').join(),
      );
      await host.control('hold', invocation: 'a');
      final a = await host.open('a');
      await host.mount();
      await host.until(() => host.activeReads('a') == 1, 'initial A read held');
      final engine = host.view(a).terminal.buffer.terminal as Terminal;
      final element = tester.state(host.findView(a));
      expect(host.painted(a), false);
      await host.open('b');
      await tester.pump();
      expect(find.text('Output b'), findsOneWidget);
      await host.control('append', text: 'beyond-initial-target\r\n');
      await host.control('releaseAndHoldNext', invocation: 'a');
      await host.until(
        () =>
            host.activeReads('a') == 1 &&
            host.cursors('a').length == 2 &&
            host.painted(a),
        'hidden A reveals its initial prefix before the held live suffix',
      );
      expect(terminalText(engine), contains('initial-259'));
      expect(terminalText(engine), isNot(contains('beyond-initial-target')));
      expect(host.hasText(a, 'Following output (catching up)'), true);
      fixture.controller.select(a);
      await tester.pump();
      await tester.pump();
      expect(host.view(a).terminal.buffer.terminal, same(engine));
      expect(tester.state(host.findView(a)), same(element));
      expect(host.painted(a), true);
      expect(host.watches('a'), 1);
      expect(host.cursors('a'), [0, 1]);
      await host.control('release', invocation: 'a');
      await host.until(
        () => terminalText(engine).contains('beyond-initial-target'),
        'live suffix resumes without resetting initial readiness',
      );
      expect(host.painted(a), true);
      expect(host.cursors('a'), [0, 1]);
      await host.unmount();
    }),
  );

  for (final mode in ['live tail', 'selection', 'explicit history']) {
    testWidgets(
      'stock warm $mode preserves same-turn native freeze and rejects stale controls',
      (tester) => tester.runAsync(() async {
        final host = await command.startReader(tester, fixture);
        await host.control(
          'append',
          text: List.generate(
            650,
            (i) => 'frozen-$i:'.padRight(78, '.'),
          ).join('\r\n'),
        );
        final a = await host.open('a');
        await host.mount();
        await host.until(
          () => host.hasText(a, 'Following output'),
          'initial A output',
        );
        final b = await host.open('b');
        await host.until(
          () => host.hasText(b, 'Following output'),
          'initial B output',
        );
        fixture.controller.select(a);
        await tester.pump();
        await tester.pump();
        if (mode == 'explicit history') {
          await tester.tap(find.text('Middle'));
          await host.until(
            () => host.hasText(a, 'Reading history'),
            'explicit middle prefix',
          );
        }
        final staleBeginning = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Beginning'))
            .onPressed!;
        final staleFollow = tester
            .widget<IconButton>(
              find.byWidgetPredicate(
                (widget) =>
                    widget is IconButton && widget.tooltip == 'Follow output',
              ),
            )
            .onPressed!;
        final engine = host.view(a).terminal.buffer.terminal as Terminal;
        final element = tester.state(host.findView(a));
        final frozen = terminalText(engine);
        if (mode != 'explicit history') {
          await host.control('hold', invocation: 'a');
          await host.control('append', text: 'held-before-freeze\r\n');
          await host.until(
            () => host.activeReads('a') == 1,
            'A suffix read held',
          );
        }
        final scroll = host.view(a).scrollController!;
        if (mode == 'selection') {
          host
              .view(a)
              .controller!
              .setSelection(
                engine.buffer.createAnchor(0, 0),
                engine.buffer.createAnchor(4, 0),
              );
        } else {
          scroll.position.pointerScroll(mode == 'live tail' ? -100 : 40);
        }
        final offset = scroll.offset;
        // No frame or event turn between the native checkpoint and selection.
        fixture.controller.select(b);
        staleBeginning();
        staleFollow();
        await host.control('release', invocation: 'a');
        await host.until(
          () => host.hasText(b, 'Following output'),
          'B catches up while A is frozen',
        );
        await host.control('append', text: '\r\nhidden-frozen-suffix\r\n');
        await host.until(
          () =>
              host.activeReads('a') == 0 &&
              terminalText(
                host.view(b).terminal,
              ).contains('hidden-frozen-suffix'),
          'late A settlement and independent B progression',
        );
        final reads = host.cursors('a');
        expect(terminalText(engine), frozen);
        fixture.controller.select(a);
        await tester.pump();
        await tester.pump();
        staleBeginning();
        staleFollow();
        await host.control('barrier');
        await tester.pump();
        expect(host.cursors('a'), reads);
        expect(host.watches('a'), 1);
        expect(host.hasText(a, 'Reading history'), true);
        expect(host.view(a).terminal.buffer.terminal, same(engine));
        expect(tester.state(host.findView(a)), same(element));
        expect(terminalText(engine), frozen);
        expect(host.view(a).scrollController!.offset, closeTo(offset, .01));
        if (mode == 'selection') {
          expect(host.view(a).controller!.selection, isNotNull);
        }
        host.view(a).scrollController!.position.pointerScroll(20000);
        if (mode != 'live tail') {
          await tester.pump();
          await host.control('barrier');
          expect(host.cursors('a'), reads);
          expect(terminalText(engine), frozen);
          await tester.tap(find.byTooltip('Follow output'));
        }
        await host.until(
          () =>
              host.hasText(a, 'Following output') &&
              terminalText(engine).contains('hidden-frozen-suffix'),
          'fresh selected interaction resumes the exact reader',
        );
        expect(
          terminalText(engine).split('hidden-frozen-suffix'),
          hasLength(2),
        );
        expect(host.watches('a'), 1);
        expect(
          host.cursors('a').where((cursor) => cursor == 0),
          hasLength(mode == 'explicit history' ? 2 : 1),
        );
        expect((host.stats['maximumReads']! as Map)['a'], 1);
        await host.unmount();
      }),
    );
  }

  testWidgets(
    'stock hidden reader failure stays local to its resident sibling',
    (tester) => tester.runAsync(() async {
      final host = await command.startReader(tester, fixture);
      await host.control('append', text: 'before-failure\r\n');
      final a = await host.open('a');
      await host.mount();
      await host.until(() => host.hasText(a, 'Following output'), 'A ready');
      final engineA = host.view(a).terminal.buffer.terminal as Terminal;
      final frozen = terminalText(engineA);
      final b = await host.open('b');
      await host.until(() => host.hasText(b, 'Following output'), 'B ready');
      final engineB = host.view(b).terminal.buffer.terminal as Terminal;
      await host.control('failNextRead', invocation: 'a');
      await host.control('append', text: 'surviving-sibling\r\n');
      await host.until(
        () =>
            host.hasText(
              a,
              'Stored output could not be read. Close and reopen to try fresh access.',
            ) &&
            terminalText(engineB).contains('surviving-sibling'),
        'hidden A fails without disturbing B',
      );
      await host.until(
        () => !(host.stats['observers']! as List).contains('a'),
        'failed watch detached',
      );
      final reads = host.cursors('a');
      fixture.controller.select(a);
      await tester.pump();
      await tester.pump();
      expect(terminalText(engineA), frozen);
      expect(find.text('Frontend unavailable.'), findsNothing);
      expect(find.textContaining('SECRET'), findsNothing);
      fixture.controller.select(b);
      await tester.pump();
      await host.control('append', text: 'still-capturing\r\n');
      await host.until(
        () => terminalText(engineB).contains('still-capturing'),
        'B remains live after failed sibling reselection',
      );
      expect(host.view(b).terminal.buffer.terminal, same(engineB));
      expect(host.cursors('a'), reads);
      expect(host.watches('a'), 1);
      expect(host.watches('b'), 1);
      expect(fixture.provider.requests, isEmpty);
      await host.unmount();
    }),
  );

  testWidgets(
    'stock two-slot LRU retires the evicted reader and reconstructs only on revisit',
    (tester) => tester.runAsync(() async {
      await fixture.close();
      fixture = PreparedConsoleFixture(presentationLimit: 2);
      final host = await command.startReader(tester, fixture);
      await host.control(
        'append',
        text: List.generate(260, (i) => 'resident-$i\r\n').join(),
      );
      final a = await host.open('a');
      await host.mount();
      await host.until(
        () => host.hasText(a, 'Following output'),
        'A initial reader',
      );
      final engineA = host.view(a).terminal.buffer.terminal as Terminal;
      final b = await host.open('b');
      await host.until(
        () => host.hasText(b, 'Following output'),
        'B initial reader',
      );
      final engineB = host.view(b).terminal.buffer.terminal as Terminal;
      final accessB = fixture.controller.residentPresentations
          .singleWhere((resident) => identical(resident.tab, b))
          .access;
      await tester.tap(find.widgetWithText(TextButton, 'Output a'));
      await tester.pump();
      expect(host.view(a).terminal.buffer.terminal, same(engineA));
      await host.control('hold', invocation: 'b');
      await host.control('append', text: 'pending-at-eviction\r\n');
      await host.until(
        () => host.activeReads('b') == 1,
        'B pending read before eviction',
      );
      final frozenB = terminalText(engineB);
      final c = await host.open('c');
      await tester.pump();
      expect(accessB.isActive, false);
      expect(fixture.controller.residentPresentations, hasLength(2));
      expect(
        fixture.controller.residentPresentations.map(
          (resident) => resident.tab,
        ),
        [a, c],
      );
      expect(host.view(a).terminal.buffer.terminal, same(engineA));
      await host.control('release', invocation: 'b');
      await host.until(
        () =>
            host.hasText(c, 'Following output') &&
            !(host.stats['observers']! as List).contains('b'),
        'evicted B detaches while surviving readers finish',
      );
      final readsB = host.cursors('b');
      await host.control('append', text: 'capture-after-eviction\r\n');
      await host.until(
        () => terminalText(engineA).contains('capture-after-eviction'),
        'resident A and capture continue without B',
      );
      expect(terminalText(engineB), frozenB);
      expect(host.cursors('b'), readsB);
      expect(host.watches('b'), 1);
      await tester.tap(find.widgetWithText(TextButton, 'Output b'));
      await tester.pump();
      await host.until(
        () =>
            host.hasText(b, 'Following output') &&
            terminalText(
              host.view(b).terminal,
            ).contains('capture-after-eviction'),
        'evicted B rebuilds a fresh prefix only when revisited',
      );
      expect(host.view(b).terminal.buffer.terminal, isNot(same(engineB)));
      expect(host.watches('b'), 2);
      expect(host.cursors('b').where((cursor) => cursor == 0), hasLength(2));
      expect(accessB.isActive, false);
      expect(fixture.controller.residentPresentations, hasLength(2));
      expect(fixture.provider.requests, isEmpty);
      await host.unmount();
    }),
  );

  for (final departure in ['hide', 'switch tab', 'leave Session']) {
    testWidgets(
      'stock Command retains immediate native scroll before $departure',
      (tester) => tester.runAsync(() async {
        final backends = await command.connect(tester, fixture);
        final connection = backends.backends.single.connection!;
        Future<Object?> control(String method, [String? text]) =>
            connection.request(method, {'text': ?text});
        Map<Object?, Object?> backendState = {};
        Future<void> until(bool Function() ready, String reason) async {
          for (var turn = 0; turn < 200; turn++) {
            // A backend acknowledgement advances real I/O without sleeps.
            backendState = (await control('barrier'))! as Map;
            await tester.pump();
            expect(tester.takeException(), isNull, reason: reason);
            if (ready()) return;
          }
          fail(
            'Did not reach $reason; visible text: '
            '${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).join(' | ')}',
          );
        }

        await control(
          'append',
          List.generate(260, (i) => 'original-$i\r\n').join(),
        );
        fixture.controller.setSession(fixture.sessionA);
        final owner = fixture.extensions
            .discover(consoleContributions)
            .singleWhere(
              (binding) =>
                  binding.id ==
                  ExtensionId('dev.adele.plugin.command-tools.output'),
            );
        Future<void> open(String key) => fixture.controller.openOrFocus(
          owner: owner,
          session: fixture.sessionA,
          descriptor: ConsoleContentDescriptor(
            key: key,
            metadata: ConsoleMetadata(title: key),
            data: const {
              'sessionId': 'a',
              'runId': 'run',
              'toolInvocationId': 'invocation',
              'title': 'Command output',
            },
          ),
        );
        await open('other output');
        final other = fixture.controller.selectedTab!;
        await open('reading output');
        final tab = fixture.controller.selectedTab!;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkbenchConsole(controller: fixture.controller),
            ),
          ),
        );
        TerminalView view() =>
            tester.widget<TerminalView>(find.byType(TerminalView));
        await until(
          () =>
              find.text('Following output').evaluate().isNotEmpty &&
              find.byType(TerminalView).evaluate().isNotEmpty &&
              terminalText(view().terminal).contains('original-259'),
          'initial stock reader catch-up',
        );
        await tester.pump();
        final previous = view();
        final frozen = terminalText(previous.terminal);
        final oldPresentation = fixture.controller.selectedPresentation;
        final scroll = previous.scrollController!;
        final liveOffset = scroll.offset;
        expect(liveOffset, greaterThan(120));

        // This is the actual native wheel path, not jumpTo or a plugin callback.
        // Revoke in the same synchronous turn: no await, microtask, or frame may
        // let the stock reader save the newly frozen mode/offset before departure.
        scroll.position.pointerScroll(-100);
        final frozenOffset = scroll.offset;
        expect(frozenOffset, closeTo(liveOffset - 100, 0.01));
        expect(find.text('Following output'), findsOneWidget);
        switch (departure) {
          case 'hide':
            fixture.controller.setVisible(false);
          case 'switch tab':
            fixture.controller.select(other);
          case 'leave Session':
            fixture.controller.setSession(fixture.sessionB);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await control('append', 'while-away\r\n');
        fixture.controller.setSession(fixture.sessionA);
        fixture.controller.setVisible(true);
        fixture.controller.select(tab);
        expect(fixture.controller.selectedTab, same(tab));
        expect(
          fixture.controller.selectedPresentation,
          isNot(same(oldPresentation)),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkbenchConsole(controller: fixture.controller),
            ),
          ),
        );
        await until(
          () => find.text('Reading history').evaluate().isNotEmpty,
          'frozen mode after immediate $departure',
        );
        await tester.pump();
        expect(view().terminal, isNot(same(previous.terminal)));
        expect(terminalText(view().terminal), frozen);
        expect(view().terminal.buffer.height, lessThanOrEqualTo(200));
        expect(view().scrollController!.offset, closeTo(frozenOffset, 0.01));
        await control('append', 'after-remount\r\n');
        await until(
          () => backendState['deliveredVersion'] == 3,
          'post-remount append delivered through generated watch',
        );
        expect(find.text('Reading history'), findsOneWidget);
        expect(terminalText(view().terminal), frozen);
        expect(view().scrollController!.offset, closeTo(frozenOffset, 0.01));
        view().scrollController!.position.pointerScroll(20000);
        await until(
          () =>
              find.text('Following output').evaluate().isNotEmpty &&
              terminalText(view().terminal).contains('after-remount'),
          'retained live-tail policy resumes on real user return',
        );
        expect(fixture.provider.requests, isEmpty);
        await tester.pumpWidget(const SizedBox.shrink());
      }),
    );
  }
}
