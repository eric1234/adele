import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/console_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:adele_desktop/terminal/environment_terminal_owner.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:xterm2/xterm.dart';

import 'support/prepared_command_reader.dart';
import 'support/prepared_console_fixture.dart';
import 'support/prepared_terminal_installation.dart';

const _contentLibrary = 'package:console_content_probe/main.dart';

void main() {
  final repositoryRoot = Directory.current.parent;
  late Directory temporary;
  late PreparedPluginCatalog catalog;
  late File contentArtifact;
  late PreparedCommandOutput command;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('prepared-console-');
    catalog = await prepareTerminalInstallation(
      repositoryRoot: repositoryRoot,
      temporary: temporary,
    );
    final program =
        (Compiler()
              ..addPlugin(flutterEvalPlugin)
              ..addPlugin(const ConsoleDeclarations())
              ..entrypoints.add(_contentLibrary))
            .compile({
              'console_content_probe': {
                'main.dart': await File(
                  '${repositoryRoot.path}/app/test/fixtures/console_content_frontend.dart',
                ).readAsString(),
              },
              'adele_ui': {
                'console_bridge.dart': await File(
                  '${repositoryRoot.path}/packages/ui/lib/console_bridge.dart',
                ).readAsString(),
              },
            });
    contentArtifact = await File(
      '${temporary.path}/content.evc',
    ).writeAsBytes(program.write());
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

  test(
    'missing optional read-only host preserves factual frontend roles',
    () async {
      final root = await Directory(
        '${temporary.path}/optional-console',
      ).create();
      final installation = await Directory('${root.path}/owner').create();
      await contentArtifact.copy('${installation.path}/frontend.evc');
      await File(
        '${installation.path}/adele_plugin.installation.json',
      ).writeAsString(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': 'test.optional-console',
            'version': '1',
            'displayName': 'Optional',
          },
          'components': {
            'frontend': {
              'artifact': 'frontend.evc',
              'presentations': [
                {
                  'role': 'console',
                  'extensionId': 'test.read-only',
                  'library': _contentLibrary,
                  'entrypoint': 'buildContent',
                  'actions': <Object?>[],
                  'readOnly': true,
                },
                {
                  'role': 'toolActivity',
                  'toolId': 'test.tool',
                  'library': _contentLibrary,
                  'inspectionExtensionId': 'test.inspection',
                  'compactExtensionId': 'test.compact',
                  'inspectionEntrypoint': 'buildContent',
                  'compactEntrypoint': 'buildContent',
                  'consoleExtensions': ['test.read-only'],
                },
              ],
            },
          },
        }),
      );
      final extensions = ExtensionRegistry();
      final frontends = ApplicationFrontendBootstrap(extensions: extensions);
      addTearDown(frontends.close);
      await frontends.start(await PreparedPluginCatalog.discover(root.path));
      expect(frontends.generations.single.state, InstalledFrontendState.active);
      expect(extensions.discover(consoleContributions), isEmpty);
      expect(
        extensions.discover(toolActivityInspectionContributions),
        hasLength(1),
      );
      expect(
        extensions.discover(toolActivityCompactPresentationContributions),
        hasLength(1),
      );
    },
  );

  Future<(PreparedFrontend, ExtensionRegistration, ConsoleBridge)> readOnly({
    bool keepAlive = false,
  }) async {
    final generation = await PreparedFrontend.load(contentArtifact);
    addTearDown(generation.invalidate);
    late ExtensionRegistration registration;
    registration = fixture.extensions.register(
      point: consoleContributions,
      id: ExtensionId('test.read-only'),
      value: fixture.host.createContribution(
        installation: catalog.installations.single,
        generation: generation,
        descriptor: PreparedConsolePresentation(
          extensionId: ExtensionId('test.read-only'),
          library: _contentLibrary,
          entrypoint: 'buildContent',
          actions: [],
          readOnly: true,
          keepAlive: keepAlive,
        ),
        isActive: () => !registration.isClosed,
      ),
    );
    final bridge =
        fixture.host.createOpeningBridge(
              installation: catalog.installations.single,
              generation: generation,
              sessionId: fixture.sessionA.id,
              consoleExtensions: [ExtensionId('test.read-only')],
              isActive: () => true,
            )
            as ConsoleBridge;
    fixture.controller.setSession(fixture.sessionA);
    return (generation, registration, bridge);
  }

  testWidgets(
    'prepared read-only content outlives opener and retains only logical state',
    (tester) => tester.runAsync(() async {
      final (generation, registration, bridge) = await readOnly();
      final result = await generation.invoke<Object?>(
        library: _contentLibrary,
        entrypoint: 'open',
        createBridge: () => bridge,
        decodeResult: copyStructuredBridgeData,
      );
      expect(result, [true, null]);
      expect(bridge.isActive, isFalse);
      final tab = fixture.controller.selectedTab!;
      expect(fixture.provider.requests, isEmpty);
      expect(fixture.provider.restores, 0);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkbenchConsole(controller: fixture.controller),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Identity: opaque; history: 0'), findsOneWidget);
      final oldButton = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Identity: opaque; history: 0'),
      );
      oldButton.onPressed!();
      fixture.controller.setVisible(false);
      await tester.pump();
      fixture.controller.setVisible(true);
      await tester.pump();
      await tester.pump();
      expect(find.text('Identity: opaque; history: 1'), findsOneWidget);
      await tester.tap(find.text('Identity: opaque; history: 1'));
      fixture.controller.setVisible(false);
      await tester.pump();
      oldButton.onPressed!();
      fixture.controller.setVisible(true);
      await tester.pump();
      await tester.pump();
      expect(find.text('Identity: opaque; history: 2'), findsOneWidget);
      fixture.controller.setSession(fixture.sessionB);
      expect(fixture.controller.eligibleTabs, isEmpty);
      fixture.controller.setSession(fixture.sessionA);
      expect(fixture.controller.selectedTab, same(tab));
      await fixture.controller.closeTab(
        tab,
        (_) async => fail('Read-only content never confirms.'),
      );
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.provider.closes, isEmpty);
      await registration.close();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    }),
  );

  test(
    'opening requires exact declared installation generation and owner',
    () async {
      final (generation, registration, bridge) = await readOnly();
      final descriptor = ConsoleContentDescriptor(
        key: 'same',
        metadata: ConsoleMetadata(title: 'Output'),
        data: const {},
      );
      expect(await bridge.open('test.unlisted', descriptor), [
        false,
        'Console content is unavailable.',
      ]);
      final otherGeneration = await PreparedFrontend.load(contentArtifact);
      addTearDown(otherGeneration.invalidate);
      final foreign =
          fixture.host.createOpeningBridge(
                installation: catalog.installations.single,
                generation: otherGeneration,
                sessionId: fixture.sessionA.id,
                consoleExtensions: [ExtensionId('test.read-only')],
                isActive: () => true,
              )
              as ConsoleBridge;
      expect(await foreign.open('test.read-only', descriptor), [
        false,
        'Console content is unavailable.',
      ]);
      expect(await bridge.open('test.read-only', descriptor), [true, null]);
      final tab = fixture.controller.selectedTab;
      expect(await bridge.open('test.read-only', descriptor), [true, null]);
      expect(fixture.controller.eligibleTabs, [tab]);
      final value = fixture.extensions
          .discover(consoleContributions)
          .singleWhere((entry) => entry.id == ExtensionId('test.read-only'))
          .value;
      await registration.close();
      fixture.extensions.register(
        point: consoleContributions,
        id: ExtensionId('test.read-only'),
        value: value,
      );
      expect(await bridge.open('test.read-only', descriptor), [
        false,
        'Console content is unavailable.',
      ]);
      await nextEventTurn();
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.provider.requests, isEmpty);
    },
  );

  for (final departure in ['failure', 'retirement', 'host close', 'dispose']) {
    testWidgets(
      'prepared content detaches resident listeners on $departure',
      (tester) => tester.runAsync(() async {
        final generation = await PreparedFrontend.load(contentArtifact);
        addTearDown(generation.invalidate);
        final contribution = fixture.host.createContribution(
          installation: catalog.installations.single,
          generation: generation,
          descriptor: PreparedConsolePresentation(
            extensionId: ExtensionId('test.listener-cleanup'),
            library: _contentLibrary,
            entrypoint: departure == 'failure' ? 'missing' : 'buildContent',
            actions: [],
            readOnly: true,
            keepAlive: true,
          ),
          isActive: () => true,
        );
        final creation = _CaptureCreation(fixture.sessionA);
        await contribution.openPrepared!(
          creation,
          ConsoleContentDescriptor(
            key: 'listener-cleanup',
            metadata: ConsoleMetadata(title: 'Output'),
            data: {'identity': 'opaque'},
          ),
        );
        expect(creation.content.keepAlive, isTrue);
        final access = _ObservedPresentation();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: creation.content.createPresentation(access)),
          ),
        );
        await tester.pump();
        if (departure == 'failure') {
          expect(find.text('Frontend unavailable.'), findsOneWidget);
        } else {
          expect(access.hasSubscribers, isTrue);
          switch (departure) {
            case 'retirement':
              access.retire();
            case 'host close':
              final closing = fixture.host.close();
              expect(access.hasSubscribers, isFalse);
              await closing;
              await tester.pump();
              expect(find.text('Frontend unavailable.'), findsOneWidget);
            case 'dispose':
              await tester.pumpWidget(const SizedBox.shrink());
          }
        }
        // Failure and resident retirement clean up even before Flutter disposes
        // the prepared subtree. A second disposal must remain harmless.
        expect(access.hasSubscribers, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await creation.content.release();
        access.dispose();
        expect(tester.takeException(), isNull);
      }),
    );
  }

  testWidgets(
    'generic eligibility prunes false and throwing hidden prepared readers only',
    (tester) => tester.runAsync(() async {
      final eligibility = {
        for (final key in ['a', 'b', 'c']) key: ReaderEligibility(),
      };
      final host = await command.startReader(
        tester,
        fixture,
        eligibility: eligibility,
      );
      try {
        await host.control('append', text: 'before-loss\r\n');
        final a = await host.open('a');
        await host.mount();
        await host.until(() => host.hasText(a, 'Following output'), 'A ready');
        final accessA = fixture.controller.residentPresentations.single.access;
        final interactionA = accessA.interaction!;
        final engineA = host.view(a).terminal.buffer.terminal as Terminal;
        final b = await host.open('b');
        await host.until(() => host.hasText(b, 'Following output'), 'B ready');
        final accessB = fixture.controller.residentPresentations.last.access;
        final interactionB = accessB.interaction!;
        final engineB = host.view(b).terminal.buffer.terminal as Terminal;
        final c = await host.open('c');
        await host.until(() => host.hasText(c, 'Following output'), 'C ready');
        final residentC = fixture.controller.residentPresentations.last;
        final interactionC = residentC.access.interaction!;
        final engineC = host.view(c).terminal.buffer.terminal as Terminal;
        final stateC = tester.state(host.findView(c));
        final workbench = tester.state(find.byType(WorkbenchConsole));
        var revocationsA = 0;
        var revocationsB = 0;
        accessA.changes.addListener(() {
          if (!accessA.isActive) revocationsA++;
        });
        accessB.changes.addListener(() {
          if (!accessB.isActive) revocationsB++;
        });
        // The fixture's generated dispatcher serializes ordinary requests:
        // holding A queues B/C reads rather than allowing three active reads.
        await host.control('hold', invocation: 'a');
        await host.control('append', text: 'held-before-loss\r\n');
        await host.until(
          () =>
              host.activeReads('a') == 1 &&
              host.hasText(b, 'Following output (catching up)') &&
              host.hasText(c, 'Following output (catching up)'),
          'A read held with B and C reads queued behind it',
        );
        expect(host.activeReads('b'), 0);
        expect(host.activeReads('c'), 0);
        expect(host.cursors('b'), [0]);
        final frozenA = terminalText(engineA);
        final frozenB = terminalText(engineB);
        final readsA = host.cursors('a');
        final readsC = host.cursors('c');
        // Queue real backend delivery, then revoke in this same synchronous
        // turn. Its notification and A/B's admitted pages must remain inert.
        final queued = host.control('append', text: 'queued-at-loss\r\n');
        eligibility['a']!.eligible = false;
        eligibility['b']!.throwEligibility = true;
        expect(fixture.controller.residentPresentations, [residentC]);
        expect(fixture.controller.selectedTab, same(c));
        expect(accessA.isActive, isFalse);
        expect(accessB.isActive, isFalse);
        expect(interactionA.isActive, isFalse);
        expect(interactionB.isActive, isFalse);
        expect(residentC.access.interaction, same(interactionC));
        expect(interactionC.isActive, isTrue);
        expect(revocationsA, 1);
        expect(revocationsB, 1);
        expect(
          eligibility.values.every((value) => value.releases == 0),
          isTrue,
        );
        await queued;
        await host.control('release', invocation: 'a');
        await host.until(
          () =>
              host.activeReads('a') == 0 &&
              host.activeReads('b') == 0 &&
              (host.stats['observers']! as List).length == 1 &&
              terminalText(engineC).contains('queued-at-loss'),
          'revoked watches detach and late pages settle without delivery',
        );
        expect(host.stats['observers'], ['c']);
        expect(terminalText(engineA), frozenA);
        expect(terminalText(engineB), frozenB);
        expect(host.cursors('a'), readsA);
        // B's already-admitted queued request may execute after revocation;
        // its reply cannot feed the old projection or admit another read.
        final readsB = host.cursors('b');
        expect(readsB, [0, 1]);
        expect(host.cursors('c').take(readsC.length), readsC);
        expect(host.cursors('c').where((cursor) => cursor == 0), [0]);
        expect(find.byType(TerminalView, skipOffstage: false), findsOneWidget);
        expect(host.view(c).terminal.buffer.terminal, same(engineC));
        expect(tester.state(host.findView(c)), same(stateC));
        expect(tester.state(find.byType(WorkbenchConsole)), same(workbench));
        expect(host.painted(c), isTrue);
        for (var turn = 0; turn < 3; turn++) {
          expect(fixture.controller.eligibleTabs, [c]);
          expect(fixture.controller.residentPresentations, [residentC]);
          eligibility['a']!.registration.updateMetadata(a.metadata);
          await tester.pump();
        }
        await host.control('append', text: 'capture-survives-loss\r\n');
        await host.until(
          () => terminalText(engineC).contains('capture-survives-loss'),
          'capture and healthy reader remain live after repeated reconciliation',
        );
        expect(host.stats['observers'], ['c']);
        expect(host.cursors('a'), readsA);
        expect(host.cursors('b'), readsB);
        expect(
          [host.watches('a'), host.watches('b'), host.watches('c')],
          [1, 1, 1],
        );
        expect(revocationsA, 1);
        expect(revocationsB, 1);
        eligibility['a']!.eligible = true;
        eligibility['b']!.throwEligibility = false;
        expect(fixture.controller.eligibleTabs, [a, b, c]);
        expect(fixture.controller.residentPresentations, [residentC]);
        expect(accessA.isActive, isFalse);
        expect(accessB.isActive, isFalse);
        expect(
          eligibility.values.every((value) => value.releases == 0),
          isTrue,
        );
        expect(fixture.provider.closes, isEmpty);
      } finally {
        await host.unmount();
      }
    }),
  );

  testWidgets(
    'generic selected eligibility loss retains same-turn checkpoint for cold return',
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
        await host.control(
          'append',
          text: List.generate(260, (i) => 'checkpoint-$i\r\n').join(),
        );
        final a = await host.open('a');
        await host.mount();
        await host.until(() => host.hasText(a, 'Following output'), 'A ready');
        final b = await host.open('b');
        await host.until(() => host.hasText(b, 'Following output'), 'B ready');
        final residentB = fixture.controller.residentPresentations.last;
        final engineB = host.view(b).terminal.buffer.terminal as Terminal;
        final stateB = tester.state(host.findView(b));
        await tester.tap(find.widgetWithText(TextButton, 'Output a'));
        await tester.pump();
        await tester.pump();
        final residentA = fixture.controller.residentPresentations.first;
        final interactionA = residentA.access.interaction!;
        final oldBeginning = tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Beginning'))
            .onPressed!;
        final oldFollow = tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.arrow_downward),
            )
            .onPressed!;
        final engineA = host.view(a).terminal.buffer.terminal as Terminal;
        final frozen = terminalText(engineA);
        final scroll = host.view(a).scrollController!;
        expect(scroll.offset, greaterThan(120));
        scroll.position.pointerScroll(-100);
        final frozenOffset = scroll.offset;
        // Do not let eval or a frame save the native freeze before revocation.
        eligibility['a']!.eligible = false;
        expect(fixture.controller.selectedTab, same(b));
        expect(residentA.access.isActive, isFalse);
        expect(interactionA.isActive, isFalse);
        expect(fixture.controller.residentPresentations, [residentB]);
        expect(residentB.access.isActive, isTrue);
        expect(eligibility['a']!.registration.isActive, isTrue);
        expect(eligibility['a']!.releases, 0);
        await tester.pump();
        expect(host.view(b).terminal.buffer.terminal, same(engineB));
        expect(tester.state(host.findView(b)), same(stateB));
        expect(host.painted(b), isTrue);
        await host.until(
          () => !(host.stats['observers']! as List).contains('a'),
          'lost selected watch detached',
        );
        final readsA = host.cursors('a');
        await host.control('append', text: 'while-ineligible\r\n');
        await host.until(
          () => terminalText(engineB).contains('while-ineligible'),
          'healthy sibling captures output during eligibility loss',
        );
        expect(host.cursors('a'), readsA);
        expect(terminalText(engineA), frozen);
        eligibility['a']!.eligible = true;
        eligibility['a']!.registration.updateMetadata(a.metadata);
        await tester.pump();
        expect(fixture.controller.selectedTab, same(b));
        expect(fixture.controller.residentPresentations, [residentB]);
        expect(host.watches('a'), 1);
        await tester.tap(find.widgetWithText(TextButton, 'Output a'));
        await tester.pump();
        await host.until(
          () => host.hasText(a, 'Reading history') && host.painted(a),
          'cold selected reader restores the same-turn native checkpoint',
        );
        expect(host.view(a).terminal.buffer.terminal, isNot(same(engineA)));
        expect(terminalText(host.view(a).terminal), frozen);
        expect(
          host.view(a).scrollController!.offset,
          closeTo(frozenOffset, .01),
        );
        expect(host.watches('a'), 2);
        expect(host.cursors('a').where((cursor) => cursor == 0), hasLength(2));
        expect(host.watches('b'), 1);
        expect(host.view(b).terminal.buffer.terminal, same(engineB));
        expect(tester.state(host.findView(b)), same(stateB));
        expect(residentA.access.isActive, isFalse);
        expect(interactionA.isActive, isFalse);
        final restoredEngine = host.view(a).terminal.buffer.terminal;
        final restoredReads = host.cursors('a');
        oldBeginning();
        oldFollow();
        await host.control('barrier');
        await tester.pump();
        expect(host.view(a).terminal.buffer.terminal, same(restoredEngine));
        expect(host.cursors('a'), restoredReads);
        expect(host.hasText(a, 'Reading history'), isTrue);
        expect(
          eligibility.values.every((value) => value.releases == 0),
          isTrue,
        );
        expect(fixture.provider.closes, isEmpty);
      } finally {
        await host.unmount();
      }
    }),
  );

  test(
    'corrupt stock artifact exposes no action or native replacement',
    () async {
      final damaged = await Directory.systemTemp.createTemp('damaged-console-');
      addTearDown(() => damaged.delete(recursive: true));
      final installation = await Directory('${damaged.path}/terminal').create();
      await File(
        '${temporary.path}/terminal/adele_plugin.installation.json',
      ).copy('${installation.path}/adele_plugin.installation.json');
      await File(
        '${installation.path}/frontend.evc',
      ).writeAsBytes([0, 1, 2, 3]);
      final isolated = PreparedConsoleFixture();
      addTearDown(isolated.close);
      await isolated.frontends.start(
        await PreparedPluginCatalog.discover(damaged.path),
      );
      isolated.controller.setSession(isolated.sessionA);
      isolated.controller.setVisible(true);
      expect(
        isolated.frontends.generations.single.state,
        InstalledFrontendState.failed,
      );
      expect(isolated.controller.actions, isEmpty);
      expect(isolated.controller.eligibleTabs, isEmpty);
      expect(isolated.provider.requests, isEmpty);
      expect(isolated.provider.restores, 0);
      expect(
        isolated.store.session(isolated.sessionA.id),
        same(isolated.sessionA),
      );
    },
  );

  testWidgets(
    'Console-action palette reads never execute EVC or provider work',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: CommandPalette(
            extensions: fixture.extensions,
            isInteractive: () => true,
          ),
        ),
      );
      expect(find.text('New Terminal'), findsNothing);
      fixture.controller.setSession(fixture.sessionA);
      fixture.controller.setVisible(false);
      await tester.enterText(find.byType(TextField), 'terminal');
      await tester.pump();
      expect(find.text('New Terminal'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isTrue);
      fixture.host.environmentAvailable = false;
      await tester.enterText(
        find.byType(TextField),
        '$terminalPluginId.new-terminal',
      );
      await tester.pump();
      expect(find.text('New Terminal'), findsOneWidget);
      expect(tester.widget<ListTile>(find.byType(ListTile)).enabled, isFalse);
      expect(find.text('Unavailable'), findsOneWidget);
      expect(fixture.controller.visible, isFalse);
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.controller.warning, isNull);
      expect(fixture.provider.restores, 0);
      expect(fixture.provider.requests, isEmpty);
      expect(fixture.owners, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'Console-action Command pending survives reveal and Session context changes',
    () async {
      final command = CommandResolver(fixture.extensions).discover().single;
      fixture.provider.openGate = Completer<void>();
      fixture.controller.setSession(fixture.sessionA);
      fixture.controller.setVisible(false);
      final opening = command.invoke();
      try {
        await nextEventTurn();
        expect(fixture.controller.visible, isTrue);
        expect(fixture.provider.requests, hasLength(1));
        expect(command.availability, CommandAvailability.disabled);
        fixture.controller.setVisible(false);
        fixture.controller.setSession(fixture.sessionPrimary);
        expect(command.availability, CommandAvailability.disabled);
        await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
        expect(fixture.controller.visible, isFalse);
        fixture.controller.setVisible(true);
        expect(fixture.controller.actions.single.isPending, isTrue);
        final duplicate = fixture.controller.invoke(
          fixture.controller.actions.single,
        );
        expect(fixture.provider.requests, hasLength(1));
        fixture.provider.openGate!.complete();
        await Future.wait([opening, duplicate]);
        expect(fixture.controller.selectedTab, isNull);
        expect(fixture.controller.eligibleTabs, isEmpty);
        expect(fixture.provider.requests.single.$1, fixture.additional.id);
        expect(command.availability, CommandAvailability.enabled);
        fixture.controller.setSession(fixture.sessionB);
        expect(fixture.controller.eligibleTabs, hasLength(1));
        expect(fixture.controller.visible, isFalse);
        fixture.controller.setVisible(true);
        expect(fixture.controller.actions.single.isPending, isFalse);
      } finally {
        if (!fixture.provider.openGate!.isCompleted) {
          fixture.provider.openGate!.complete();
        }
        await opening;
      }
    },
  );

  test(
    'Console-action EVC failure is a safe Console warning before provider work',
    () async {
      final root = await Directory('${temporary.path}/failed-action').create();
      final installation = await Directory('${root.path}/terminal').create();
      await File(
        '${temporary.path}/terminal/frontend.evc',
      ).copy('${installation.path}/frontend.evc');
      final manifest =
          jsonDecode(
                await File(
                  '${temporary.path}/terminal/adele_plugin.installation.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      // The real stock view entrypoint requires a surface bridge. It resolves at
      // activation, but invoking it as an action fails before a Terminal request.
      manifest['components']['frontend']['presentations'][0]['actions'][0]['entrypoint'] =
          'buildTerminal';
      await File(
        '${installation.path}/adele_plugin.installation.json',
      ).writeAsString(jsonEncode(manifest));
      final isolated = PreparedConsoleFixture();
      addTearDown(isolated.close);
      await isolated.frontends.start(
        await PreparedPluginCatalog.discover(root.path),
      );
      expect(
        isolated.frontends.generations.single.state,
        InstalledFrontendState.active,
      );
      isolated.controller.setSession(isolated.sessionA);
      isolated.controller.setVisible(false);
      final command = CommandResolver(isolated.extensions).discover().single;
      expect(command.availability, CommandAvailability.enabled);
      expect(isolated.controller.warning, isNull);
      await command.invoke();
      expect(isolated.controller.visible, isTrue);
      expect(isolated.controller.warning, 'The console could not be created.');
      expect(isolated.provider.requests, isEmpty);
      expect(isolated.provider.restores, 0);
      expect(isolated.controller.eligibleTabs, isEmpty);
      expect(command.availability, CommandAvailability.enabled);
      expect(isolated.frontends.generations.single.failure, isNull);
    },
  );

  for (final retirement in ['command', 'console', 'raw console', 'frontend']) {
    test(
      'Console-action $retirement retirement fences callbacks and same-ID replacements',
      () async {
        final commands = CommandResolver(fixture.extensions);
        final captured = commands.discover().single;
        final callback = captured.binding.value.invoke;
        final availability = captured.binding.value.availability;
        final console = fixture.extensions
            .discover(consoleContributions)
            .single;
        final activation = fixture.frontends.generations.single;
        final targetRegistration = activation.registrations.singleWhere(
          (registration) => registration.owns(console),
        );
        await fixture.createTerminal();
        final tab = fixture.controller.selectedTab!;
        switch (retirement) {
          case 'command':
            await activation.retire(commandContributions, captured.binding.id);
            expect(console.validate, returnsNormally);
            expect(tab.isActive, isTrue);
            expect(fixture.provider.closes, isEmpty);
            await fixture.createTerminal();
            expect(fixture.controller.eligibleTabs, hasLength(2));
          case 'console':
            await activation.retire(consoleContributions, console.id);
          case 'raw console':
            final retiring = targetRegistration.close();
            // Registration closure is synchronous, ahead of registry listeners.
            var replacementCalls = 0;
            final nativeReplacement = fixture.extensions.register(
              point: consoleContributions,
              id: console.id,
              value: ConsoleContribution(
                actions: [
                  ConsoleCreationAction(
                    id: 'new-terminal',
                    label: 'Replacement',
                    create: (_) async => replacementCalls++,
                  ),
                ],
              ),
            );
            expect(availability(), CommandAvailability.hidden);
            await expectLater(
              Future<void>.sync(callback),
              throwsA(isA<CommandUnavailable>()),
            );
            expect(replacementCalls, 0);
            await retiring;
            await nextEventTurn();
            expect(commands.discover(), isEmpty);
            await activation.retire(consoleContributions, console.id);
            expect(nativeReplacement.isClosed, isFalse);
            await nativeReplacement.close();
          case 'frontend':
            await activation.close();
        }
        await nextEventTurn();
        expect(commands.discover(), isEmpty);
        expect(
          captured.binding.validate,
          throwsA(isA<StaleExtensionBinding>()),
        );
        expect(captured.availability, CommandAvailability.disabled);
        expect(availability(), CommandAvailability.hidden);
        if (retirement != 'command') {
          expect(console.validate, throwsA(isA<StaleExtensionBinding>()));
          expect(tab.isActive, isFalse);
          expect(fixture.controller.eligibleTabs, isEmpty);
          expect(fixture.provider.closes, ['resource-1']);
        } else {
          await activation.retire(consoleContributions, console.id);
        }

        final replacement = ApplicationFrontendBootstrap(
          extensions: fixture.extensions,
          consoleHost: fixture.host,
        );
        // Closing an activation leaves the shared Console host available.
        addTearDown(() async {
          for (final generation in replacement.generations) {
            await generation.close();
          }
        });
        await replacement.start(catalog);
        final fresh = commands.resolve(captured.id);
        expect(fresh.binding.id, captured.binding.id);
        expect(fresh.binding.isSameRegistration(captured.binding), isFalse);
        await activation.close();
        final requests = fixture.provider.requests.length;
        fixture.controller.setVisible(false);
        await expectLater(
          captured.invoke(),
          throwsA(isA<StaleExtensionBinding>()),
        );
        await expectLater(
          Future<void>.sync(callback),
          throwsA(isA<CommandUnavailable>()),
        );
        expect(fixture.controller.visible, isFalse);
        expect(fixture.provider.requests, hasLength(requests));
        expect(fresh.binding.validate, returnsNormally);
        await fresh.invoke();
        expect(fixture.controller.visible, isTrue);
        expect(fixture.provider.requests, hasLength(requests + 1));
        expect(fixture.provider.requests.last.$1, fixture.additional.id);
      },
    );
  }

  test(
    'passive context uses exact Session authority, never Task primary',
    () async {
      expect(
        fixture.frontends.generations.single.state,
        InstalledFrontendState.active,
      );
      expect(
        fixture.host.environmentForSession(fixture.sessionA),
        fixture.additional,
      );
      expect(
        fixture.store.primaryEnvironmentFor(fixture.task.id),
        fixture.primary,
      );
      expect(fixture.controller.actions, isEmpty);
      fixture.controller.setSession(fixture.sessionA);
      expect(fixture.controller.visible, isFalse);
      fixture.controller.setVisible(true);
      expect(fixture.controller.actions.single.label, 'New Terminal');
      expect(fixture.provider.requests, isEmpty);
      expect(fixture.provider.restores, 0);
      expect(fixture.controller.eligibleTabs, isEmpty);
      await fixture.createTerminal();
      expect(fixture.provider.requests.single.$1, fixture.additional.id);
      expect(
        fixture.provider.requests.single.$2.launchKind,
        EnvironmentTerminalLaunchKind.defaultShell,
      );
      expect(fixture.terminals.forEnvironment(fixture.primary.id), isEmpty);
      final owner = fixture.owners.single;
      expect(owner.state, EnvironmentTerminalState.running);
      fixture.controller.setSession(null);
      expect(fixture.controller.actions, isEmpty);
      expect(fixture.controller.eligibleTabs, isEmpty);
      fixture.controller.setSession(fixture.sessionB);
      expect(fixture.controller.eligibleTabs, hasLength(1));
      expect(fixture.owners.single, same(owner));
      fixture.controller.setSession(fixture.sessionPrimary);
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.provider.closes, isEmpty);
      expect(fixture.provider.requests, hasLength(1));
      final fabricated = Session(
        id: fixture.sessionA.id,
        taskId: fixture.task.id,
        strategyId: fixture.sessionA.strategyId,
      );
      expect(fixture.host.environmentForSession(fabricated), isNull);
      fixture.controller.setSession(fabricated);
      await fixture.controller.invoke(fixture.controller.actions.single);
      expect(fixture.provider.requests, hasLength(1));
      expect(fixture.controller.warning, isNotNull);
    },
  );

  testWidgets(
    'Terminal and read-only contribution coexist and own only their tabs',
    (tester) => tester.runAsync(() async {
      var evidence = 'running';
      var released = 0;
      late ConsoleTabRegistration readOnly;
      fixture.extensions.register(
        point: consoleContributions,
        id: ExtensionId('test.read-only'),
        value: ConsoleContribution(
          actions: [
            ConsoleCreationAction(
              id: 'output',
              label: 'Open output',
              create: (access) async {
                readOnly = access.open(
                  ConsoleContent(
                    metadata: ConsoleMetadata(title: 'Command output'),
                    isEligible: (_) => true,
                    createPresentation: (_) => const Text('Evidence'),
                    closeAdvice: () =>
                        const ConsoleCloseAdvice.noConfirmation(),
                    release: () async {
                      released++;
                      return ConsoleCleanupResult();
                    },
                  ),
                );
              },
            ),
          ],
        ),
      );
      await nextEventTurn();
      await fixture.createTerminal();
      final terminal = fixture.controller.selectedTab!;
      await fixture.controller.invoke(
        fixture.controller.actions.singleWhere(
          (action) => action.id == 'output',
        ),
      );
      final output = fixture.controller.selectedTab!;
      evidence = 'completed evidence';
      readOnly.updateMetadata(
        ConsoleMetadata(title: evidence, status: ConsoleStatus.completed),
      );
      expect(fixture.controller.eligibleTabs, [terminal, output]);
      expect(terminal.metadata.title, 'Terminal 1');
      expect(output.metadata.status, ConsoleStatus.completed);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkbenchConsole(controller: fixture.controller),
          ),
        ),
      );
      await tester.pump();
      expect(find.widgetWithText(TextButton, 'Terminal 1'), findsOneWidget);
      expect(find.widgetWithText(TextButton, evidence), findsOneWidget);
      expect(find.byType(WorkbenchConsole), findsOneWidget);
      expect(find.byType(TabBar), findsNothing);
      expect(find.text('Evidence'), findsOneWidget);
      await readOnly.requestRemoval();
      expect(evidence, 'completed evidence');
      expect(released, 1);
      expect(fixture.provider.closes, isEmpty);
      expect(fixture.controller.eligibleTabs, [terminal]);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
  );

  test(
    'completion cleanup failure remains visible and dismissal retains warning',
    () async {
      await fixture.createTerminal();
      final tab = fixture.controller.selectedTab!;
      fixture.provider.cleanup = Completer<void>();
      fixture.provider.complete('resource-1');
      await nextEventTurn();
      fixture.provider.cleanup!.completeError(StateError('PRIVATE_CLEANUP'));
      await nextEventTurn();
      expect(tab.isActive, isTrue);
      expect(tab.metadata.status, ConsoleStatus.failed);
      expect(tab.metadata.description, isNot(contains('PRIVATE_CLEANUP')));
      await fixture.controller.closeTab(tab, (message) async {
        expect(message.message, contains('unconfirmed'));
        return true;
      });
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.controller.warning, contains('could not be confirmed'));
      expect(fixture.provider.closes, ['resource-1']);
    },
  );

  test(
    'exit during confirmation and late acceptance do not release replacement',
    () async {
      await fixture.createTerminal();
      final old = fixture.controller.selectedTab!;
      final answer = Completer<bool>();
      final closing = fixture.controller.closeTab(old, (_) => answer.future);
      fixture.provider.complete('resource-1');
      await nextEventTurn();
      await fixture.createTerminal();
      final replacement = fixture.controller.selectedTab!;
      answer.complete(true);
      await closing;
      expect(fixture.controller.eligibleTabs, [replacement]);
      expect(fixture.provider.closes, ['resource-1']);
      expect(fixture.owners.single.state, EnvironmentTerminalState.running);
    },
  );

  test(
    'admitted creation finishes in original Environment after navigation',
    () async {
      fixture.provider.openGate = Completer<void>();
      fixture.controller.setSession(fixture.sessionA);
      fixture.controller.setVisible(true);
      final opening = fixture.controller.invoke(
        fixture.controller.actions.single,
      );
      await nextEventTurn();
      expect(fixture.provider.requests, hasLength(1));
      fixture.controller.setSession(fixture.sessionPrimary);
      fixture.provider.openGate!.complete();
      await opening;
      expect(fixture.controller.selectedTab, isNull);
      expect(fixture.controller.eligibleTabs, isEmpty);
      expect(fixture.owners, hasLength(1));
      fixture.controller.setSession(fixture.sessionB);
      expect(fixture.controller.eligibleTabs, hasLength(1));
      expect(fixture.provider.requests.single.$1, fixture.additional.id);
    },
  );

  test('forced shutdown during opening fences late native owner', () async {
    fixture.provider.openGate = Completer<void>();
    fixture.controller.setSession(fixture.sessionA);
    fixture.controller.setVisible(true);
    final opening = fixture.controller.invoke(
      fixture.controller.actions.single,
    );
    await nextEventTurn();
    final owner = fixture.owners.single;
    final closing = fixture.controller.close();
    fixture.provider.openGate!.complete();
    await opening;
    await closing;
    expect(owner.surface.isDisposed, isTrue);
    expect(fixture.controller.eligibleTabs, isEmpty);
    expect(fixture.owners, isEmpty);
  });

  test(
    'frontend retirement cleans its exact content without confirmation',
    () async {
      await fixture.createTerminal();
      final activation = fixture.frontends.generations.single;
      await activation.retire(
        consoleContributions,
        ExtensionId('dev.adele.plugin.terminal.console'),
      );
      await nextEventTurn();
      expect(fixture.controller.actions, isEmpty);
      expect(fixture.owners, isEmpty);
      expect(fixture.provider.closes, ['resource-1']);
    },
  );
}

final class _ObservedPresentation extends ChangeNotifier
    implements ConsolePresentationAccess {
  @override
  bool isActive = true;
  @override
  Listenable get changes => this;
  @override
  ConsoleInteractionAccess? get interaction => null;
  bool get hasSubscribers => hasListeners;

  void retire() {
    isActive = false;
    notifyListeners();
  }
}

final class _CaptureCreation implements ConsoleCreationAccess {
  _CaptureCreation(this.session);
  @override
  final Session session;
  @override
  bool get isActive => true;
  late ConsoleContent content;

  @override
  ConsoleTabRegistration open(ConsoleContent content) {
    this.content = content;
    return _CapturedRegistration();
  }
}

final class _CapturedRegistration implements ConsoleTabRegistration {
  @override
  bool get isActive => true;
  @override
  void updateMetadata(ConsoleMetadata metadata) {}
  @override
  Future<void> requestRemoval() async {}
}
