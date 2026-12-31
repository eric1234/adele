import 'dart:async';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/session_accessory_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';

import '../../../../../app/tool/model_configuration_frontend_compiler.dart';

const _session = 'session-A';
const _clear = 'No Model Preset';
const _unselected = 'Model Preset: $_clear';
const _empty =
    'No Model Presets configured. Create Model Presets in Global Settings.';
const _incomplete = 'Model Preset catalog is incomplete.';
const _catalogUnavailable = 'Model Preset catalog is unavailable.';
const _selectionUnavailable = 'Model Preset selection is unavailable.';
const _unconfirmed =
    'Change not confirmed. Refresh to check the current selection.';
const _private = 'PRIVATE-backend-diagnostic';

void main() {
  late File artifact;
  late PreparedFrontend frontend;
  late _Backend backend;

  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('preset-selector-');
    addTearDown(() => directory.delete(recursive: true));
    artifact = File('${directory.path}/frontend.evc');
    await artifact.writeAsBytes(
      await compileModelConfigurationFrontend(
        repositoryRoot: Directory.current.parent.parent.parent.parent,
      ),
    );
  });
  setUp(() async {
    frontend = await PreparedFrontend.load(artifact);
    addTearDown(frontend.invalidate);
    backend = _Backend();
  });

  Future<void> mount(WidgetTester tester, [_Backend? owner]) async {
    await tester.pumpWidget(_host(frontend, owner ?? backend));
    await tester.pumpAndSettle();
  }

  testWidgets('mount resolves once and never polls on rebuild', (tester) async {
    final gate = backend.resolutionGate = Completer<void>();
    await mount(tester);
    expect(find.text('Loading Model Presets...'), findsOneWidget);
    expect(find.text(_unselected), findsNothing);
    expect(backend.resolutions, [
      {'sessionId': _session},
    ]);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Model Preset: Reviewer'), findsOneWidget);
    expect(
      find.text('Model Preset changes apply to newly prepared Runs.'),
      findsOneWidget,
    );
    await mount(tester);
    await tester.pump(const Duration(minutes: 1));
    expect(backend.resolutions, hasLength(1));
    expect(backend.reads, isEmpty);
    expect(backend.writes, isEmpty);
  });

  testWidgets(
    'empty is not selectable; Refresh reflects creation, rename, replacement and clearing',
    (tester) async {
      backend.selected = _selection(null, 0);
      backend.presets = [];
      await mount(tester);
      expect(find.text(_empty), findsOneWidget);
      expect(find.text(_unselected), findsOneWidget);
      expect(find.widgetWithText(TextButton, _unselected), findsNothing);
      backend.presets = [_preset('work', 'Writer')];
      backend.selected = _selection('work', 1);
      await _tap(tester, 'Refresh');
      expect(find.text(_empty), findsNothing);
      expect(find.text('Model Preset: Writer'), findsOneWidget);
      backend.presets = [_preset('a', 'Early'), _preset('work', 'Renamed')];
      await _tap(tester, 'Refresh');
      expect(find.text('Model Preset: Renamed'), findsOneWidget);
      backend.presets.removeLast();
      backend.selected = _selection('a', 2);
      await _tap(tester, 'Refresh');
      expect(find.text('Model Preset: Early'), findsOneWidget);
      backend.presets = [];
      backend.selected = _selection(null, 3);
      await _tap(tester, 'Refresh');
      expect(find.text(_empty), findsOneWidget);
      expect(find.textContaining('Configured '), findsNothing);
      expect(find.textContaining('Requested effort'), findsNothing);
      expect(backend.resolutions, hasLength(5));
      expect(backend.reads, isEmpty);
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets(
    'opening refreshes the baseline and disambiguates authored qualified labels',
    (tester) async {
      await mount(tester);
      backend.selected = _selection('alpha', 5);
      backend.presets = [
        _preset('alpha', 'Draft'),
        _preset('beta', 'Draft'),
        _preset('lookalike', 'Draft (alpha)'),
        _preset('blank', '  '),
      ];
      await _tap(tester, 'Model Preset: Reviewer');
      expect(backend.resolutions, hasLength(2));
      expect(backend.reads, isEmpty);
      expect(find.text('Writer'), findsNothing);
      expect(find.text('Model Preset: Draft (alpha)'), findsOneWidget);
      double row(String label) => tester.getTopLeft(find.text(label)).dy;
      expect(row('Draft (alpha)'), lessThan(row('Draft (beta)')));
      expect(row('Draft (beta)'), lessThan(row('Draft (alpha) (lookalike)')));
      expect(row('Draft (alpha) (lookalike)'), lessThan(row('blank')));
      await _tap(tester, 'Draft (beta)');
      expect(backend.writes, [_write('beta', 5)]);
      expect(find.text('Model Preset: Draft (beta)'), findsOneWidget);
      await _tap(tester, 'Model Preset: Draft (beta)');
      await _tap(tester, 'Draft (alpha)');
      expect(backend.writes, [_write('beta', 5), _write('alpha', 6)]);
    },
  );

  testWidgets(
    'clipped choices keep full-name order and No Model Preset is a real record only',
    (tester) async {
      final prefix = 'M' * 50;
      final clipped = '${'M' * 37}...';
      backend.selected = _selection('long-b', 1);
      backend.presets = [
        _preset('long-b', '${prefix}A'),
        _preset('long-a', '${prefix}B'),
        _preset('named-none', _clear),
      ];
      await mount(tester);
      await _tap(tester, 'Model Preset: $clipped (long-b)');
      expect(find.textContaining(prefix), findsNothing);
      expect(
        tester.getTopLeft(find.text('$clipped (long-b)')).dy,
        lessThan(tester.getTopLeft(find.text('$clipped (long-a)')).dy),
      );
      expect(find.text(_clear), findsNothing);
      await _tap(tester, '$clipped (long-a)');
      await _tap(tester, 'Model Preset: $clipped (long-a)');
      await _tap(tester, '$_clear (named-none)');
      expect(find.text('Model Preset: $_clear (named-none)'), findsOneWidget);
      expect(backend.writes, [_write('long-a', 1), _write('named-none', 2)]);
    },
  );

  testWidgets(
    'metadata refreshes at the same revision and display stays bounded',
    (tester) async {
      backend.selected = _selection('work', 1);
      await mount(tester);
      expect(
        find.text('Configured provider: test.local.work-v2'),
        findsOneWidget,
      );
      expect(
        find.text('Configured model:  Org/Model.Mixed+v2 '),
        findsOneWidget,
      );
      expect(find.text('Requested effort: unspecified'), findsOneWidget);
      for (final effort in ['none', 'high']) {
        backend.presets = [
          _preset(
            'work',
            'Renamed',
            effort: effort,
            model: 'x' * 200,
            provider: '${'p' * 200}.work',
          ),
        ];
        await _tap(tester, 'Refresh');
        expect(find.text('Model Preset: Renamed'), findsOneWidget);
        expect(find.text('Requested effort: $effort'), findsOneWidget);
        expect(find.text('Requested effort: unspecified'), findsNothing);
        expect(find.text('Configured model: ${'x' * 37}...'), findsOneWidget);
        expect(
          find.text('Configured provider: ${'p' * 37}...'),
          findsOneWidget,
        );
      }
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets('partial catalogs never imply empty, deletion or a default', (
    tester,
  ) async {
    backend.selected = _selection('omitted', 6);
    backend.complete = false;
    backend.presets = [];
    await mount(tester);
    const unresolved = 'Model Preset: Unresolved Model Preset: omitted';
    expect(find.text(unresolved), findsOneWidget);
    expect(find.text(_incomplete), findsOneWidget);
    expect(find.text(_empty), findsNothing);
    expect(find.text(_unselected), findsNothing);
    backend.presets = [_preset('work', 'Writer')];
    await _tap(tester, 'Refresh');
    await _tap(tester, unresolved);
    await _tap(tester, 'Writer');
    await _tap(tester, 'Refresh');
    expect(find.text('Model Preset: Writer'), findsOneWidget);
    expect(find.text('Requested effort: unspecified'), findsOneWidget);
    expect(find.text(_incomplete), findsOneWidget);
    backend.selected = _selection(null, 8);
    await _tap(tester, 'Refresh');
    expect(find.textContaining('Configured '), findsNothing);
    await _tap(tester, 'Model Preset: Unresolved');
    await _tap(tester, 'Writer');
    expect(backend.writes, [_write('work', 6), _write('work', 8)]);
  });

  for (final failure in ['catalog_unavailable', 'outcome_uncertain']) {
    testWidgets(
      '$failure on resolution requires read-only recovery, never replay',
      (tester) async {
        await mount(tester);
        backend.resolutionFailure = failure;
        if (failure == 'outcome_uncertain') {
          backend.selected = _selection('work', 2);
        }
        await _tap(tester, 'Model Preset: Reviewer');
        expect(find.text(_catalogUnavailable), findsOneWidget);
        expect(find.text(_selectionUnavailable), findsOneWidget);
        expect(find.text(_unconfirmed), findsOneWidget);
        expect(find.textContaining('Configured '), findsNothing);
        expect(find.text(_empty), findsNothing);
        expect(find.text('Writer'), findsNothing);
        expect(find.textContaining(_private), findsNothing);
        backend.resolutionFailure = null;
        await tester.pump(const Duration(minutes: 1));
        expect(backend.reads, isEmpty);
        backend.readFails = true;
        await _tap(tester, 'Refresh');
        expect(find.text(_unconfirmed), findsOneWidget);
        backend.readFails = false;
        await _tap(tester, 'Refresh');
        expect(find.text(_unconfirmed), findsNothing);
        expect(
          find.text('Refresh to load Model Preset choices.'),
          findsOneWidget,
        );
        expect(
          find.text(
            'Model Preset: Unresolved Model Preset: ${backend.selected.selectedPresetId}',
          ),
          findsOneWidget,
        );
        expect(backend.reads, hasLength(2));
        expect(backend.resolutions, hasLength(2));
        await _tap(tester, 'Refresh');
        final label = failure == 'outcome_uncertain' ? 'Writer' : 'Reviewer';
        expect(find.text('Model Preset: $label'), findsOneWidget);
        expect(backend.resolutions, hasLength(3));
        expect(backend.writes, isEmpty);
      },
    );
  }

  testWidgets(
    'a foreign Session cannot supply a resolution or recovery baseline',
    (tester) async {
      backend.selected = _selection('work', 7, session: 'session-B');
      await mount(tester);
      await _tap(tester, 'Refresh');
      expect(find.text(_selectionUnavailable), findsOneWidget);
      expect(find.text('Model Preset: Writer'), findsNothing);
      expect(backend.resolutions, hasLength(1));
      expect(backend.reads, hasLength(1));
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets(
    'invalid wire resolutions discard open choices and require reconciliation',
    (tester) async {
      const choice = {
        'presetId': 'other',
        'name': 'Reviewer',
        'model': {'providerId': 'test.review', 'modelId': 'R'},
        'reasoningEffort': null,
      };
      const selection = {
        'sessionId': _session,
        'selectedPresetId': 'other',
        'revision': 1,
      };
      await mount(tester);
      for (final invalid in [
        {
          'choices': [choice, choice],
        },
        {
          'choices': [
            choice,
            {...choice, 'presetId': 'aux'},
          ],
        },
        {
          'choices': [
            {...choice, 'reasoningEffort': _private},
          ],
        },
        {
          'choices': [
            {
              ...choice,
              'model': {'providerId': _private, 'modelId': 'M'},
            },
          ],
        },
        {
          'selection': {...selection, 'revision': 0},
        },
        {
          'selection': {...selection, 'revision': 2147483648},
        },
        {
          'selection': {...selection, 'selectedPresetId': null},
        },
        {
          'selection': {...selection, 'selectedPresetId': 'missing'},
        },
        {
          'isComplete': false,
          'selection': {...selection, 'selectedPresetId': 'not valid'},
        },
      ]) {
        await _tap(tester, 'Model Preset: Reviewer');
        final stale = _button(tester, 'Writer');
        backend.selectionChannel.invalidReply = {
          'selection': selection,
          'isComplete': true,
          'choices': [choice],
          ...invalid,
        };
        await _tap(tester, 'Refresh');
        stale();
        await tester.pumpAndSettle();
        expect(find.text(_unconfirmed), findsOneWidget, reason: '$invalid');
        expect(find.text('Writer'), findsNothing);
        expect(find.textContaining(_private), findsNothing);
        backend.selectionChannel.invalidReply = null;
        final before = backend.resolutions.length;
        await _tap(tester, 'Refresh');
        expect(backend.resolutions, hasLength(before));
        await _tap(tester, 'Refresh');
      }
      expect(backend.writes, isEmpty);
    },
  );

  testWidgets(
    'only a single acknowledged activation changes details, without reloading',
    (tester) async {
      backend.selected = _selection('other', 7);
      await mount(tester);
      await _tap(tester, 'Model Preset: Reviewer');
      final gate = backend.ackGate = Completer<void>();
      await tester.tap(find.text('Writer'));
      await tester.tap(find.text('Writer'));
      await tester.pumpAndSettle();
      expect(find.text('Saving selection...'), findsOneWidget);
      expect(find.text('Model Preset: Writer'), findsNothing);
      expect(find.text('Configured provider: test.review'), findsOneWidget);
      expect(find.text('Requested effort: none'), findsOneWidget);
      expect(backend.writes, [_write('work', 7)]);
      gate.complete();
      await tester.pumpAndSettle();
      expect(
        find.text('Configured provider: test.local.work-v2'),
        findsOneWidget,
      );
      expect(
        find.text('Configured model:  Org/Model.Mixed+v2 '),
        findsOneWidget,
      );
      expect(find.text('Requested effort: unspecified'), findsOneWidget);
      expect(backend.resolutions, hasLength(2));
      expect(backend.reads, isEmpty);
      await _tap(tester, 'Model Preset: Writer');
      await _tap(tester, 'Reviewer');
      expect(backend.writes, [_write('work', 7), _write('other', 8)]);
    },
  );

  testWidgets('a retained choice cannot borrow the revision read by Refresh', (
    tester,
  ) async {
    backend.selected = _selection('other', 2);
    await mount(tester);
    await _tap(tester, 'Model Preset: Reviewer');
    final chooseAtTwo = _button(tester, 'Writer');
    backend.selected = _selection('other', 5);
    await _tap(tester, 'Refresh');
    chooseAtTwo();
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    await _tap(tester, 'Writer');
    expect(backend.writes, [_write('work', 5)]);
  });

  for (final failure in ['stale_revision', 'outcome_uncertain']) {
    testWidgets('$failure requires explicit reconciliation, never replay', (
      tester,
    ) async {
      backend.selected = _selection('other', 2);
      await mount(tester);
      await _tap(tester, 'Model Preset: Reviewer');
      final committed = failure == 'outcome_uncertain';
      if (!committed) backend.selected = _selection('other', 13);
      backend.writeFailure = failure;
      await _tap(tester, 'Writer');
      expect(find.text(_unconfirmed), findsOneWidget);
      expect(find.text('Model Preset: Writer'), findsNothing);
      expect(find.textContaining(_private), findsNothing);
      expect(find.textContaining('Configured '), findsNothing);
      backend.writeFailure = null;
      await tester.pump(const Duration(minutes: 1));
      expect(backend.reads, isEmpty);
      expect(backend.writes, [_write('work', 2)]);
      backend.readFails = true;
      await _tap(tester, 'Refresh');
      expect(find.text(_unconfirmed), findsOneWidget);
      backend.readFails = false;
      await _tap(tester, 'Refresh');
      expect(find.text(_unconfirmed), findsNothing);
      expect(
        find.text('Refresh to load Model Preset choices.'),
        findsOneWidget,
      );
      expect(backend.reads, hasLength(2));
      expect(backend.resolutions, hasLength(2));
      await _tap(tester, 'Refresh');
      expect(backend.writes, [_write('work', 2)]);
      await _tap(
        tester,
        committed ? 'Model Preset: Writer' : 'Model Preset: Reviewer',
      );
      await _tap(tester, committed ? 'Reviewer' : 'Writer');
      expect(backend.writes, [
        _write('work', 2),
        committed ? _write('other', 3) : _write('work', 13),
      ]);
    });
  }

  for (final reply in [
    _selection('work', 2, session: 'session-B'),
    _selection('other', 2),
    _selection(null, 2),
    _selection('work', 1),
    _selection('work', 3),
  ]) {
    testWidgets(
      'ack ${reply.sessionId}/${reply.selectedPresetId}/${reply.revision} cannot authorize another write',
      (tester) async {
        await mount(tester);
        await _tap(tester, 'Model Preset: Reviewer');
        backend.writeReply = reply;
        await _tap(tester, 'Writer');
        expect(find.text(_unconfirmed), findsOneWidget);
        expect(find.text('Model Preset: Writer'), findsNothing);
        await _tap(tester, 'Refresh');
        expect(find.text(_unconfirmed), findsNothing);
        expect(backend.reads, hasLength(1));
        expect(backend.resolutions, hasLength(2));
        expect(backend.writes, [_write('work', 1)]);
      },
    );
  }

  testWidgets('a late resolution cannot replace the next Session', (
    tester,
  ) async {
    backend.selected = _selection('work', 1);
    final gate = backend.resolutionGate = Completer<void>();
    await mount(tester);
    final next = _Backend(session: 'session-B');
    await mount(tester, next);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Model Preset: Reviewer'), findsOneWidget);
    expect(find.text('Model Preset: Writer'), findsNothing);
    expect(next.resolutions, [
      {'sessionId': 'session-B'},
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('presentation retirement fences a still visible button', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Model Preset: Reviewer');
    frontend.invalidate();
    await tester.tap(find.text('Writer'));
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an admitted update can commit without publishing its late reply to the next Session',
    (tester) async {
      await mount(tester);
      await _tap(tester, 'Model Preset: Reviewer');
      final gate = backend.ackGate = Completer<void>();
      await _tap(tester, 'Writer');
      expect(backend.selected.selectedPresetId, 'work');
      final next = _Backend(session: 'session-B');
      await mount(tester, next);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text('Model Preset: Reviewer'), findsOneWidget);
      expect(find.text('Model Preset: Writer'), findsNothing);
      expect(backend.writes, [_write('work', 1)]);
      expect(next.resolutions, [
        {'sessionId': 'session-B'},
      ]);
      expect(next.writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('retired owning-backend access cannot target a replacement', (
    tester,
  ) async {
    await mount(tester);
    await _tap(tester, 'Model Preset: Reviewer');
    final oldChoice = _button(tester, 'Writer');
    backend.owning.invalidate();
    oldChoice();
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    final replacement = _Backend();
    await mount(tester, replacement);
    await _tap(tester, 'Model Preset: Reviewer');
    oldChoice();
    await tester.pumpAndSettle();
    expect(backend.writes, isEmpty);
    expect(replacement.writes, isEmpty);
    await _tap(tester, 'Writer');
    expect(replacement.writes, [_write('work', 1)]);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _tap(WidgetTester tester, String label) async {
  final text = find.text(label);
  expect(text, findsOneWidget);
  await tester.ensureVisible(text);
  await tester.tap(text);
  await tester.pumpAndSettle();
}

VoidCallback _button(WidgetTester tester, String label) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, label))
    .onPressed!;

Widget _host(PreparedFrontend frontend, _Backend backend) => MaterialApp(
  home: Scaffold(
    body: frontend.createPresentation(
      key: ObjectKey(backend),
      library: modelConfigurationFrontendLibrary,
      entrypoint: 'buildModelPresetSelector',
      createBridge: () => PreparedFrontendBridges([
        SessionAccessoryBridge(
          sessionId: backend.session,
          validateAccess: () {},
          onEnd: backend.owning.invalidate,
        ),
        backend.owning,
      ]),
    ),
  ),
);

ModelPresetSelectionChoice _preset(
  String id,
  String name, {
  String? effort,
  String provider = 'test.local.work-v2',
  String model = ' Org/Model.Mixed+v2 ',
}) => ModelPresetSelectionChoice(
  presetId: id,
  name: name,
  model: ModelPresetModelReference(providerId: provider, modelId: model),
  reasoningEffort: effort,
);

ModelPresetSelectionSnapshot _selection(
  String? id,
  int revision, {
  String session = _session,
}) => ModelPresetSelectionSnapshot(
  sessionId: session,
  selectedPresetId: id,
  revision: revision,
);

Map<String, Object?> _write(String id, int revision) => {
  'sessionId': _session,
  'selectedPresetId': id,
  'expectedRevision': revision,
};

final class _Backend implements ModelPresetSelectionService {
  _Backend({this.session = _session});
  final String session;
  late final selectionChannel = _Channel(
    ModelPresetSelectionServiceDispatcher(this),
  );
  late final owning = OwningBackendBridge(
    channels: {modelPresetSelectionServiceId: selectionChannel},
    validateBinding: () {},
  );
  List<Map<String, Object?>> get reads => selectionChannel.payloads(
    modelPresetSelectionServiceReadSessionSelectionId,
  );
  List<Map<String, Object?>> get writes => selectionChannel.payloads(
    modelPresetSelectionServiceUpdateSessionSelectionId,
  );
  List<Map<String, Object?>> get resolutions => selectionChannel.payloads(
    modelPresetSelectionServiceResolveSessionSelectionId,
  );
  late var selected = _selection('other', 1, session: session);
  var presets = [
    _preset(
      'other',
      'Reviewer',
      provider: 'test.review',
      model: 'R',
      effort: 'none',
    ),
    _preset('work', 'Writer'),
  ];
  var complete = true;
  var readFails = false;
  String? resolutionFailure;
  String? writeFailure;
  ModelPresetSelectionSnapshot? writeReply;
  Completer<void>? resolutionGate;
  Completer<void>? ackGate;

  @override
  Future<ModelPresetSelectionSnapshot> readSessionSelection(
    String sessionId,
  ) async {
    if (readFails) {
      throw const ModelPresetSelectionFailure(
        code: 'storage_unavailable',
        message: _private,
      );
    }
    return selected;
  }

  @override
  Future<ModelPresetSelectionResolution> resolveSessionSelection(
    String sessionId,
  ) async {
    await resolutionGate?.future;
    if (resolutionFailure case final code?) {
      throw ModelPresetSelectionFailure(code: code, message: _private);
    }
    return ModelPresetSelectionResolution(
      selection: selected,
      isComplete: complete,
      choices: presets,
    );
  }

  @override
  Future<ModelPresetSelectionSnapshot> updateSessionSelection(
    String sessionId,
    String? selectedPresetId,
    int expectedRevision,
  ) async {
    final next = _selection(
      selectedPresetId,
      expectedRevision + 1,
      session: sessionId,
    );
    if (writeFailure == null || writeFailure == 'outcome_uncertain') {
      selected = next;
    }
    await ackGate?.future;
    if (writeFailure case final code?) {
      throw ModelPresetSelectionFailure(code: code, message: _private);
    }
    return writeReply ?? next;
  }
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  final calls = <(String, Map<String, Object?>)>[];
  Object? invalidReply;

  List<Map<String, Object?>> payloads(String method) => [
    for (final call in calls)
      if (call.$1 == method) call.$2,
  ];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    calls.add((method, payload));
    if (invalidReply case final reply?) return reply;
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
