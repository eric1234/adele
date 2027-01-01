import 'dart:async';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/session_accessory_bridge.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../app/tool/agent_configuration_frontend_compiler.dart';

const _session = 'session-opaque';
const _degraded = 'Live Agent updates unavailable. Reopen the Session.';
const _incomplete = 'Agent catalog is incomplete.';
const _unavailable = 'Agent catalog is unavailable.';
const _readFailed = 'Agent selection is unavailable.';
const _private = 'PRIVATE: not selector display text';

void main() {
  late File artifact;
  late PreparedFrontend generation;
  late _Backend backend;

  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('agent-selector-');
    addTearDown(() => directory.delete(recursive: true));
    artifact = File('${directory.path}/frontend.evc');
    await artifact.writeAsBytes(
      await compileAgentConfigurationFrontend(
        repositoryRoot: Directory.current.parent.parent.parent.parent,
      ),
    );
  });
  setUp(() async {
    generation = await PreparedFrontend.load(artifact);
    addTearDown(generation.invalidate);
    backend = _Backend();
  });

  Future<void> mount(WidgetTester tester) async {
    await tester.pumpWidget(_host(generation, backend));
    await tester.pumpAndSettle();
  }

  Future<void> notify(WidgetTester tester) async {
    backend.changed!();
    await tester.pumpAndSettle();
  }

  testWidgets('subscribe before resolving once and never poll on rebuild', (
    tester,
  ) async {
    final gate = backend.resolutionGate = Completer<void>();
    await mount(tester);
    expect(find.text('Loading Agents...'), findsOneWidget);
    expect(find.textContaining('Agent:'), findsNothing);
    expect(backend.resolutions, [
      {'sessionId': _session},
    ]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Agent: Reviewer'), findsOneWidget);
    expect(find.text('Writer'), findsNothing);
    expect(find.text('Refresh'), findsNothing);
    expect(find.text('Retry'), findsNothing);
    await mount(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(backend.events, ['subscribe', 'resolve']);
    expect(backend.resolutions, hasLength(1));
    expect(backend.reads, isEmpty);
    expect(backend.writes, isEmpty);
  });

  testWidgets(
    'changes during initial and follow-up reads coalesce at admission',
    (tester) async {
      final first = backend.resolutionGate = Completer<void>();
      await mount(tester);
      backend.agents = [_agent('review', 'Second')];
      for (var i = 0; i < 3; i++) {
        await notify(tester); // Separate bridge delivery frames.
      }
      expect(backend.resolutions, hasLength(1));
      final second = backend.resolutionGate = Completer<void>();
      first.complete();
      await tester.pumpAndSettle();
      expect(backend.resolutions, hasLength(2));
      backend.agents = [_agent('review', 'Latest')];
      await notify(tester);
      await notify(tester);
      expect(backend.resolutions, hasLength(2));
      second.complete();
      await tester.pumpAndSettle();
      expect(find.text('Agent: Latest'), findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      expect(backend.events, ['subscribe', 'resolve', 'resolve', 'resolve']);
    },
  );

  testWidgets(
    'expanded choices stay visible but cannot borrow an unchanged revision',
    (tester) async {
      await mount(tester);
      await _tap(tester, 'Agent: Reviewer');
      final stale = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Writer'))
          .onPressed!;
      final gate = backend.resolutionGate = Completer<void>();
      await notify(tester);
      expect(find.text('Writer'), findsOneWidget);
      expect(find.text('Loading Agents...'), findsNothing);
      stale();
      backend.agents = [
        _agent('author', 'Author'),
        _agent('review', 'Reviewer'),
      ];
      await notify(tester);
      expect(backend.resolutions, hasLength(3));
      gate.complete();
      await tester.pumpAndSettle();
      expect(backend.resolutions, hasLength(4));
      expect(find.text('Writer'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Author')).dy,
        lessThan(tester.getTopLeft(find.text('Reviewer')).dy),
      );
      stale();
      await tester.pumpAndSettle();
      expect(backend.writes, isEmpty);
      await _tap(tester, 'Author');
      expect(backend.writes, [_write('author', 1)]);
    },
  );

  testWidgets(
    'an update holds changes until acknowledgement then resolves once, collapsed',
    (tester) async {
      await mount(tester);
      await _tap(tester, 'Agent: Reviewer');
      final gate = backend.writeGate = Completer<void>();
      await _tap(tester, 'Writer');
      backend.agents = [_agent('author', 'Changed')];
      await notify(tester);
      await notify(tester);
      expect(backend.events, ['subscribe', 'resolve', 'resolve', 'write']);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Agent: Changed'), findsOneWidget);
      expect(find.text('Changed'), findsNothing);
      expect(backend.reads, isEmpty);
      expect(backend.resolutions, hasLength(3));
      expect(backend.writes, [_write('author', 1)]);
    },
  );

  testWidgets(
    'denied observation leaves manual recovery and explicit selection available',
    (tester) async {
      backend.live = false;
      backend.agents = [];
      backend.selection = _selection(null, 0);
      await mount(tester);
      expect(find.text(_degraded), findsOneWidget);
      expect(find.text('Refresh'), findsNothing);
      backend.live = true; // Retry cannot acquire a new grant.
      backend.agents = [
        _agent('review', 'Reviewer'),
        _agent('author', 'Writer'),
      ];
      backend.selection = _selection('review', 1);
      await _tap(tester, 'Retry');
      await _tap(tester, 'Agent: Reviewer');
      await _tap(tester, 'Writer');
      expect(find.text('Agent: Writer'), findsOneWidget);
      expect(find.text(_degraded), findsOneWidget);
      expect(backend.events, ['resolve', 'resolve', 'resolve', 'write']);
    },
  );

  testWidgets(
    'opening takes both order and baseline from the fresh resolution',
    (tester) async {
      await mount(tester);
      final prefix = 'A' * 45;
      final clipped = '${'A' * 37}...';
      backend.agents = [
        _agent('z', '${prefix}a'),
        _agent('a', '${prefix}b'),
        _agent('blank', '  '),
      ];
      backend.selection = _selection('a', 7);
      await _tap(tester, 'Agent: Reviewer');
      expect(backend.resolutions, hasLength(2));
      expect(find.text('Agent: $clipped (a)'), findsOneWidget);
      expect(find.text('No Agent'), findsNothing);
      expect(find.text('blank'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('$clipped (z)')).dy,
        lessThan(tester.getTopLeft(find.text('$clipped (a)')).dy),
      );
      await _tap(tester, '$clipped (z)');
      expect(backend.writes, [_write('z', 7)]);
      expect(find.text('Agent: $clipped (z)'), findsOneWidget);
    },
  );

  testWidgets('duplicate labels and an authored No Agent remain real choices', (
    tester,
  ) async {
    backend.agents = [
      _agent('actual', 'No Agent'),
      _agent('author', 'Writer'),
      _agent('review', 'Writer'),
    ];
    await mount(tester);
    await _tap(tester, 'Agent: Writer (review)');
    expect(find.text('No Agent'), findsNothing);
    expect(find.text('Writer (author)'), findsOneWidget);
    expect(find.text('Writer (review)'), findsOneWidget);
    await _tap(tester, 'No Agent (actual)');
    expect(find.text('Agent: No Agent (actual)'), findsOneWidget);
    expect(backend.writes, [_write('actual', 1)]);
  });

  testWidgets('no optimistic selection, duplicate write or borrowed revision', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Agent: Reviewer');
    final stale = tester
        .widget<TextButton>(find.widgetWithText(TextButton, 'Writer'))
        .onPressed!;
    backend.selection = _selection('review', 7);
    await notify(tester);
    stale();
    expect(backend.writes, isEmpty);
    final gate = backend.writeGate = Completer<void>();
    // Activate twice before Flutter can rebuild the enabled button.
    await tester.tap(find.text('Writer'));
    await tester.tap(find.text('Writer'));
    await tester.pumpAndSettle();
    expect(find.text('Saving selection...'), findsOneWidget);
    expect(find.text('Agent: Writer'), findsNothing);
    expect(backend.writes, [_write('author', 7)]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Agent: Writer'), findsOneWidget);
    expect(backend.resolutions, hasLength(3));
    expect(backend.reads, isEmpty);
    await _tap(tester, 'Agent: Writer');
    await _tap(tester, 'Reviewer');
    expect(backend.writes, [_write('author', 7), _write('review', 8)]);
  });

  testWidgets(
    'confirmed empty shrinks, stays subscribed and reappears without opening',
    (tester) async {
      backend.agents = [];
      backend.selection = _selection(null, 0);
      await mount(tester);
      void expectHidden() {
        expect(find.byType(Text), findsNothing);
        expect(find.byType(TextButton), findsNothing);
        expect(
          find.byWidgetPredicate((w) => w is SizedBox && w.width == 300),
          findsNothing,
        );
        expect(
          tester.getSize(
            find.byWidgetPredicate(
              (w) => w is SizedBox && w.width == 0 && w.height == 0,
            ),
          ),
          Size.zero,
        );
      }

      expectHidden();
      final gate = backend.resolutionGate = Completer<void>();
      backend.agents = [_agent('author', 'Writer')];
      backend.selection = _selection('author', 1);
      await notify(tester);
      expectHidden();
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Agent: Writer'), findsOneWidget);
      backend.agents = [_agent('early', 'Early'), _agent('author', 'Renamed')];
      await notify(tester);
      expect(find.text('Agent: Renamed'), findsOneWidget);
      expect(find.text('Early'), findsNothing);
      backend.agents.removeLast();
      backend.selection = _selection('early', 2);
      await notify(tester);
      expect(find.text('Agent: Early'), findsOneWidget);
      await _tap(tester, 'Agent: Early');
      backend.agents.clear();
      backend.selection = _selection(null, 3);
      await notify(tester);
      expectHidden();
      backend.agents = [_agent('again', 'Again')];
      backend.selection = _selection('again', 4);
      await notify(tester);
      expect(find.text('Agent: Again'), findsOneWidget);
      expect(find.text('Again'), findsNothing);
      expect(backend.events.where((e) => e == 'subscribe'), hasLength(1));
      expect(backend.resolutions, hasLength(7));
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets(
    'incomplete is not empty and allows a positively observed choice',
    (tester) async {
      backend.selection = _selection('omitted', 4);
      backend.complete = false;
      backend.agents = [];
      await mount(tester);
      expect(find.text(_incomplete), findsOneWidget);
      expect(find.text('Agent: Unresolved Agent: omitted'), findsOneWidget);
      backend.agents = [_agent('author', 'Writer')];
      await _tap(tester, 'Retry');
      await _tap(tester, 'Agent: Unresolved Agent: omitted');
      await _tap(tester, 'Writer');
      expect(find.text('Agent: Writer'), findsOneWidget);
      expect(find.text(_incomplete), findsOneWidget);
      expect(backend.writes, [_write('author', 4)]);
      await notify(tester);
      expect(find.text('Agent: Writer'), findsOneWidget);
      expect(find.text(_incomplete), findsOneWidget);
      backend.selection = _selection(null, 6);
      await notify(tester);
      await _tap(tester, 'Agent: Unresolved');
      expect(find.text('Writer'), findsOneWidget);
      expect(find.text('No Agent'), findsNothing);
    },
  );

  for (final code in ['catalog_unavailable', 'outcome_uncertain']) {
    testWidgets(
      '$code during resolution requires a read, never automatic replay',
      (tester) async {
        backend.resolutionFailure = code;
        if (code == 'catalog_unavailable') {
          backend.selection = _selection(null, 0);
        }
        await mount(tester);
        expect(find.text(_unavailable), findsOneWidget);
        expect(find.text(_readFailed), findsNothing);
        expect(find.textContaining(_private), findsNothing);
        expect(find.text('Agent: No Agent'), findsNothing);
        expect(find.text('Retry'), findsOneWidget);
        backend.resolutionFailure = null;
        if (code == 'outcome_uncertain') {
          expect(find.text('Agent: Unresolved Agent: review'), findsOneWidget);
        }
        await tester.pump(const Duration(minutes: 1));
        expect(backend.reads, [
          {'sessionId': _session},
        ]);
        expect(backend.resolutions, hasLength(1));
        backend.selection = _selection('review', 1);
        await _tap(tester, 'Retry');
        expect(find.text('Agent: Reviewer'), findsOneWidget);
        expect(backend.resolutions, hasLength(2));
        expect(backend.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'a notification failure reads storage before serving pending demand',
    (tester) async {
      await mount(tester);
      backend.resolutionFailure = 'outcome_uncertain';
      final gate = backend.readGate = Completer<void>();
      await notify(tester);
      expect(backend.events, ['subscribe', 'resolve', 'resolve', 'read']);
      backend.resolutionFailure = null;
      backend.agents = [_agent('review', 'After recovery')];
      await notify(tester);
      await notify(tester);
      expect(backend.resolutions, hasLength(2));
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Agent: After recovery'), findsOneWidget);
      expect(find.textContaining(_private), findsNothing);
      expect(backend.events, [
        'subscribe',
        'resolve',
        'resolve',
        'read',
        'resolve',
      ]);
      expect(backend.writes, isEmpty);
    },
  );

  for (final retry in [true, false]) {
    testWidgets(
      'failed reconciliation fences ${retry ? 'Retry' : 'a change'} behind a fresh read',
      (tester) async {
        await mount(tester);
        await _tap(tester, 'Agent: Reviewer');
        backend.writeFailure = 'outcome_uncertain';
        backend.selectionFails = true;
        await _tap(tester, 'Writer');
        expect(find.text(_readFailed), findsOneWidget);
        expect(find.textContaining('Agent:'), findsNothing);
        expect(find.textContaining(_private), findsNothing);
        await tester.pump(const Duration(minutes: 1));
        expect(backend.events, [
          'subscribe',
          'resolve',
          'resolve',
          'write',
          'read',
        ]);
        backend.selectionFails = false;
        final gate = backend.readGate = Completer<void>();
        if (retry) {
          await _tap(tester, 'Retry');
        } else {
          await notify(tester);
        }
        expect(backend.reads, hasLength(2));
        expect(backend.resolutions, hasLength(2));
        gate.complete();
        await tester.pumpAndSettle();
        expect(find.text('Agent: Writer'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
        expect(backend.resolutions, hasLength(3));
        expect(backend.writes, [_write('author', 1)]);
      },
    );
  }

  testWidgets(
    'invalidation during an uncertain update survives its mandatory read',
    (tester) async {
      await mount(tester);
      await _tap(tester, 'Agent: Reviewer');
      backend.writeFailure = 'stale_revision';
      final write = backend.writeGate = Completer<void>();
      final read = backend.readGate = Completer<void>();
      await _tap(tester, 'Writer');
      backend.selection = _selection('review', 9);
      backend.agents = [_agent('review', 'Winner')];
      await notify(tester);
      write.complete();
      await tester.pumpAndSettle();
      expect(backend.events, [
        'subscribe',
        'resolve',
        'resolve',
        'write',
        'read',
      ]);
      read.complete();
      await tester.pumpAndSettle();
      expect(find.text('Agent: Winner'), findsOneWidget);
      expect(backend.resolutions, hasLength(3));
      expect(backend.writes, [_write('author', 1)]);
    },
  );

  for (final code in ['stale_revision', 'outcome_uncertain']) {
    testWidgets(
      '$code on update requires reconciliation before the next write',
      (tester) async {
        backend.agents.insert(0, _agent('editor', 'Editor'));
        await mount(tester);
        await _tap(tester, 'Agent: Reviewer');
        final uncertain = code == 'outcome_uncertain';
        if (!uncertain) backend.selection = _selection('editor', 8);
        backend.writeFailure = code;
        await _tap(tester, 'Writer');
        expect(find.textContaining(_private), findsNothing);
        backend.writeFailure = null;
        await tester.pump(const Duration(minutes: 1));
        final label = uncertain ? 'Agent: Writer' : 'Agent: Editor';
        expect(find.text(label), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
        expect(backend.reads, hasLength(1));
        expect(backend.resolutions, hasLength(2));
        expect(backend.writes, [_write('author', 1)]);
        await _tap(tester, label);
        await _tap(tester, uncertain ? 'Reviewer' : 'Writer');
        expect(backend.writes, [
          _write('author', 1),
          _write(uncertain ? 'review' : 'author', uncertain ? 2 : 8),
        ]);
      },
    );
  }

  testWidgets('an unseen winner invalidates previously complete choices', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Agent: Reviewer');
    backend.selection = _selection('editor', 2);
    backend.writeFailure = 'stale_revision';
    await _tap(tester, 'Writer');
    expect(find.text('Agent: Unresolved Agent: editor'), findsOneWidget);
    expect(find.text(_unavailable), findsOneWidget);
    expect(find.byType(TextButton), findsOneWidget);
    expect(backend.reads, hasLength(1));
    expect(backend.resolutions, hasLength(2));
    backend.agents = [_agent('editor', 'Editor')];
    await _tap(tester, 'Retry');
    expect(find.text('Agent: Editor'), findsOneWidget);
    expect(backend.writes, [_write('author', 1)]);
  });

  testWidgets(
    'foreign Session responses cannot authorize a change or recovery',
    (tester) async {
      backend.selection = _selection('author', 5, session: 'not-presented');
      await mount(tester);
      expect(find.text(_readFailed), findsOneWidget);
      expect(find.text('Agent: Writer'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(backend.resolutions, hasLength(1));
      expect(backend.reads, hasLength(1));
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets('inconsistent complete resolution retires even open choices', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Agent: Reviewer');
    backend.selection = _selection('missing', 2);
    await notify(tester);
    expect(find.text(_unavailable), findsOneWidget);
    expect(find.text('Writer'), findsNothing);
    expect(find.text('Agent: Unresolved Agent: missing'), findsOneWidget);
    expect(backend.reads, hasLength(1));
    expect(backend.writes, isEmpty);
  });

  for (final ack in [
    _selection('author', 2, session: 'wrong'),
    _selection('review', 2),
    _selection('author', 3),
  ]) {
    testWidgets(
      'malformed update ack ${ack.sessionId}/${ack.selectedAgentId}/${ack.revision} needs a read',
      (tester) async {
        await mount(tester);
        await _tap(tester, 'Agent: Reviewer');
        backend.invalidAck = ack;
        await _tap(tester, 'Writer');
        expect(find.text('Retry'), findsNothing);
        expect(backend.reads, hasLength(1));
        expect(backend.resolutions, hasLength(2));
        expect(find.text('Agent: Writer'), findsOneWidget);
        expect(backend.writes, [_write('author', 1)]);
      },
    );
  }

  testWidgets('disposal unsubscribes and cancels a queued notification', (
    tester,
  ) async {
    await mount(tester);
    final notify = backend.changed!;
    notify();
    await tester.pumpWidget(const SizedBox.shrink());
    notify();
    await tester.pumpAndSettle();
    expect(backend.events, ['subscribe', 'resolve', 'cancel']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'retirement fences a pending follow-up before the held operation settles',
    (tester) async {
      await mount(tester);
      final gate = backend.resolutionGate = Completer<void>();
      await notify(tester);
      await notify(tester);
      generation.invalidate();
      gate.complete();
      await tester.pumpAndSettle();
      expect(backend.events, ['subscribe', 'resolve', 'resolve', 'cancel']);
      expect(find.text('Frontend unavailable.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a late automatic resolution cannot replace the next Session', (
    tester,
  ) async {
    final gate = backend.resolutionGate = Completer<void>();
    await mount(tester);
    expect(find.text('Loading Agents...'), findsOneWidget);
    await notify(tester);
    final other = _Backend(session: 'other')
      ..selection = _selection('author', 4, session: 'other');
    await tester.pumpWidget(_host(generation, other));
    await tester.pumpAndSettle();
    expect(find.text('Agent: Writer'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Agent: Writer'), findsOneWidget);
    expect(find.text('Agent: Reviewer'), findsNothing);
    expect(backend.resolutions, [
      {'sessionId': _session},
    ]);
    expect(backend.changed, isNull);
    expect(other.resolutions, [
      {'sessionId': 'other'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('retirement rejects a still-visible choice before unmount', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Agent: Reviewer');
    generation.invalidate();
    // Flutter has not rebuilt yet, and the button was enabled on the last frame.
    await tester.tap(find.text('Writer'));
    await tester.pumpAndSettle();
    expect(find.text('Frontend unavailable.'), findsOneWidget);
    expect(backend.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a retired write cannot publish to the next Session', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Agent: Reviewer');
    final gate = backend.writeGate = Completer<void>();
    await _tap(tester, 'Writer');
    expect(backend.writes, [_write('author', 1)]);
    // Retire before Flutter removes the old subtree/callbacks. A new
    // presentation has a distinct runtime even when it uses identical bytes.
    generation.invalidate();
    await tester.pumpAndSettle();
    expect(find.text('Frontend unavailable.'), findsOneWidget);
    final next = await tester.runAsync(() => PreparedFrontend.load(artifact));
    addTearDown(next!.invalidate);
    final other = _Backend(session: 'different-session');
    await tester.pumpWidget(_host(next, other));
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Agent: Reviewer'), findsOneWidget);
    expect(find.text('Agent: Writer'), findsNothing);
    expect(backend.writes, [_write('author', 1)]);
    expect(other.resolutions, [
      {'sessionId': 'different-session'},
    ]);
    expect(other.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Widget _host(PreparedFrontend generation, _Backend backend) => MaterialApp(
  home: Scaffold(
    body: generation.createPresentation(
      key: ObjectKey(backend),
      library: agentConfigurationFrontendLibrary,
      entrypoint: 'buildAgentSelector',
      createBridge: () {
        final owning = OwningBackendBridge(
          channels: {agentSelectionServiceId: backend.selectionChannel},
          validateBinding: () {},
        );
        return PreparedFrontendBridges([
          SessionAccessoryBridge(
            sessionId: backend.session,
            validateAccess: () {},
            onEnd: owning.invalidate,
            observation: backend.observation,
          ),
          owning,
        ]);
      },
    ),
  ),
);

AgentSelectionChoice _agent(String id, String name) =>
    AgentSelectionChoice(id: id, name: name);

AgentSelectionSnapshot _selection(
  String? id,
  int revision, {
  String session = _session,
}) => AgentSelectionSnapshot(
  sessionId: session,
  selectedAgentId: id,
  revision: revision,
);

Map<String, Object?> _write(String id, int revision) => {
  'sessionId': _session,
  'selectedAgentId': id,
  'expectedRevision': revision,
};

final class _Backend implements AgentSelectionService {
  _Backend({this.session = _session});
  final String session;
  late final selectionChannel = _Channel(AgentSelectionServiceDispatcher(this));
  List<Map<String, Object?>> get resolutions =>
      selectionChannel.payloads(agentSelectionServiceResolveSessionSelectionId);
  List<Map<String, Object?>> get reads =>
      selectionChannel.payloads(agentSelectionServiceReadSessionSelectionId);
  List<Map<String, Object?>> get writes =>
      selectionChannel.payloads(agentSelectionServiceUpdateSessionSelectionId);
  late var selection = _selection('review', 1, session: session);
  var agents = [_agent('review', 'Reviewer'), _agent('author', 'Writer')];
  var complete = true;
  var selectionFails = false;
  String? resolutionFailure;
  AgentSelectionSnapshot? invalidAck;
  String? writeFailure;
  Completer<void>? resolutionGate;
  Completer<void>? writeGate;
  Completer<void>? readGate;
  final events = <String>[];
  bool live = true;
  VoidCallback? changed;

  SessionAccessoryRecordObservation get observation => (
    isCurrent: () => live,
    subscribe: (notify, closed) {
      events.add('subscribe');
      changed = notify;
      return () {
        events.add('cancel');
        changed = null;
      };
    },
  );

  @override
  Future<AgentSelectionSnapshot> readSessionSelection(String sessionId) async {
    events.add('read');
    await readGate?.future;
    if (selectionFails) {
      throw const AgentSelectionFailure(
        code: 'storage_unavailable',
        message: _private,
      );
    }
    return selection;
  }

  @override
  Future<AgentSelectionResolution> resolveSessionSelection(
    String sessionId,
  ) async {
    events.add('resolve');
    // A held reply represents the observation at admission, not release.
    final snapshot = AgentSelectionResolution(
      selection: selection,
      isComplete: complete,
      choices: agents,
    );
    await resolutionGate?.future;
    if (resolutionFailure case final code?) {
      throw AgentSelectionFailure(code: code, message: _private);
    }
    return snapshot;
  }

  @override
  Future<AgentSelectionSnapshot> updateSessionSelection(
    String sessionId,
    String? selectedAgentId,
    int expectedRevision,
  ) async {
    events.add('write');
    await writeGate?.future;
    final next = _selection(
      selectedAgentId,
      expectedRevision + 1,
      session: sessionId,
    );
    if (writeFailure case final code?) {
      if (code == 'outcome_uncertain') selection = next;
      throw AgentSelectionFailure(code: code, message: _private);
    }
    selection = next;
    return invalidAck ?? next;
  }
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  final calls = <(String, Map<String, Object?>)>[];

  List<Map<String, Object?>> payloads(String method) => [
    for (final call in calls)
      if (call.$1 == method) call.$2,
  ];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    calls.add((method, payload));
    final response = await dispatcher.dispatch({
      'kind': 'request',
      'requestId': calls.length,
      'method': method,
      'payload': payload,
    });
    if (response['ok'] != true) {
      throw _WireFailure(response['error']! as Map<String, Object?>);
    }
    return response['payload'];
  }
}

final class _WireFailure implements AdeleRemoteFailure {
  const _WireFailure(this.error);
  final Map<String, Object?> error;
  @override
  String? get declaredFailureType => error['declaredFailureType'] as String?;
  @override
  String get code => error['code']! as String;
  @override
  String get message => error['message']! as String;
  @override
  Map<String, Object?> get details => error['details']! as Map<String, Object?>;
}
