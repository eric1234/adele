import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:model_configuration_backend/model_configuration_backend.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:test/test.dart';

void main() {
  late _Selections selections;
  late ModelPresetRunPreferenceBackend backend;
  setUp(() {
    selections = _Selections();
    backend = ModelPresetRunPreferenceBackend(selections);
  });
  tearDown(() => expect(selections.unexpectedCalls, isEmpty));

  test('only confirmed empty configuration permits abstention', () async {
    for (final revision in [0, 3]) {
      selections.observe = () => _resolution(null, [], revision: revision);
      expect(await backend.captureRun('session', 'run-$revision'), isNull);
    }
    expect(selections.resolutions, ['session', 'session']);
  });

  test(
    'invalid Session or Run identity is rejected before selection',
    () async {
      for (final (session, run) in [
        ('', 'run'),
        (' session', 'run'),
        ('session', ''),
        ('session', 'run '),
      ]) {
        await expectLater(
          backend.captureRun(session, run),
          throwsFormatException,
        );
      }
      expect(selections.resolutions, isEmpty);
    },
  );

  test('even a null selection must belong to the requested Session', () async {
    selections.observe = () => _resolution(null, [], session: 'other');
    await expectLater(
      backend.captureRun('session', 'run'),
      _stateFailure('Model Preset selection does not match the Session.'),
    );
    expect(selections.resolutions, ['session']);
  });

  test(
    'returns exact authored configuration without provider or credential lookup',
    () async {
      final efforts = [null, ...ModelReasoningEffort.values];
      for (final (i, effort) in efforts.indexed) {
        selections.observe = () => _resolution('review', [
          // Same editable name, different record ID.
          _preset(id: 'other', model: 'do-not-use'),
          _preset(effort: effort?.name),
        ], complete: false);
        final result = (await backend.captureRun('session', 'run-$i'))!;
        expect(result.providerId, _unregisteredProvider);
        expect(result.modelId, _model);
        expect(result.reasoningEffort, effort?.name);
        expect(selections.resolutions, List.filled(i + 1, 'session'));
      }
    },
  );

  test(
    'invalid authored provider or model cannot become an abstention or be repaired',
    () async {
      for (final (provider, model) in [
        ('', _model),
        (' $_unregisteredProvider', _model),
        (_unregisteredProvider.toUpperCase(), _model),
        (_private, _model),
        ('a.${'b' * RunModelPreference.maxProviderIdLength}', _model),
        (_unregisteredProvider, ''),
        (_unregisteredProvider, '  '),
        (_unregisteredProvider, '$_private\nmodel'),
        (_unregisteredProvider, 'x' * (modelCatalogMaxModelIdLength + 1)),
      ]) {
        selections.observe = () =>
            _resolution('review', [_preset(provider: provider, model: model)]);
        await expectLater(backend.captureRun('session', 'run'), _failed);
      }
    },
  );

  test('one fresh definition per Run even at the same revision', () async {
    final original = (await backend.captureRun('session', 'run-a'))!;
    selections.observe = () => _resolution('review', [
      _preset(provider: 'test.provider', model: 'new-model', effort: 'none'),
    ]);
    final edited = (await backend.captureRun('session', 'run-b'))!;
    expect(
      (edited.providerId, edited.modelId, edited.reasoningEffort),
      ('test.provider', 'new-model', 'none'),
    );
    expect(
      (original.providerId, original.modelId, original.reasoningEffort),
      (_unregisteredProvider, _model, null),
    );
    expect(selections.resolutions, ['session', 'session']);
  });

  test(
    'partial observations never prove absence or authorize substitution',
    () async {
      for (final id in [null, 'omitted']) {
        for (final visible in [false, true]) {
          selections.observe = () =>
              _resolution(id, [if (visible) _preset()], complete: false);
          await expectLater(
            backend.captureRun('session', 'run'),
            _stateFailure(
              'Model Preset selection is unresolved in the incomplete catalog.',
            ),
          );
        }
      }
    },
  );

  test(
    'resolution failures never disclose diagnostics or reuse a preference',
    () async {
      expect(await backend.captureRun('session', 'first'), isNotNull);
      for (final code in [
        'corrupt_state',
        'storage_unavailable',
        'catalog_unavailable',
        'outcome_uncertain',
      ]) {
        selections.observe = () =>
            throw ModelPresetSelectionFailure(code: code, message: _private);
        await expectLater(backend.captureRun('session', code), _failed);
      }
      expect(selections.resolutions, hasLength(5));
    },
  );

  test(
    'malformed, ambiguous or inconsistent resolutions fail closed',
    () async {
      for (final observe in [
        () => _resolution('review', [_preset(effort: _private)]),
        () => _resolution('review', [_preset(), _preset(model: _private)]),
        () => _resolution('missing', [_preset()]),
        () => _resolution(null, [_preset()]),
      ]) {
        selections.observe = observe;
        await expectLater(backend.captureRun('session', 'bad'), _failed);
      }
    },
  );
}

final _failed = _stateFailure('Model Preset selection could not be resolved.');

const _private = '/private/records SELECT credential-reference';
const _unregisteredProvider = 'dev.adele.unregistered.account-42';
const _model = '  Org/Model.v2+Fine:Tuned@beta  ';

Matcher _stateFailure(String message) => throwsA(
  isA<StateError>().having((e) => e.message, 'safe diagnostic', message),
);

ModelPresetSelectionChoice _preset({
  String id = 'review',
  String provider = _unregisteredProvider,
  String model = _model,
  String? effort,
}) => ModelPresetSelectionChoice(
  presetId: id,
  name: 'review',
  model: ModelPresetModelReference(providerId: provider, modelId: model),
  reasoningEffort: effort,
);

ModelPresetSelectionResolution _resolution(
  String? id,
  List<ModelPresetSelectionChoice> choices, {
  String session = 'session',
  int revision = 1,
  bool complete = true,
}) => ModelPresetSelectionResolution(
  selection: ModelPresetSelectionSnapshot(
    sessionId: session,
    selectedPresetId: id,
    revision: revision,
  ),
  isComplete: complete,
  choices: choices,
);

final class _Selections implements ModelPresetSelectionService {
  ModelPresetSelectionResolution Function() observe = () =>
      _resolution('review', [_preset()]);
  final resolutions = <String>[];
  final unexpectedCalls = <Symbol>[];

  @override
  Future<ModelPresetSelectionResolution> resolveSessionSelection(
    String sessionId,
  ) async {
    resolutions.add(sessionId);
    return observe();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls.add(invocation.memberName);
    throw UnsupportedError('Run capture must only resolve.');
  }
}
