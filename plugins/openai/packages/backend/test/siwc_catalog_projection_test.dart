import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:openai_model_provider_backend/src/siwc_catalog_projection.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

Map<String, Object?> _listed(Object? slug) => {
  'visibility': 'list',
  'slug': slug,
};

void main() {
  late SiwcSession session;
  setUpAll(() async {
    session = await SiwcTestTokens().session(now: DateTime.utc(2030));
  });

  ModelCatalogSnapshot project(List<Object?> rows) =>
      projectSiwcCatalog({'models': rows}, session);

  test('projects only listed rows, exact IDs and optional display names', () {
    const label = ' Sol \u00e9dition ';
    final snapshot = project([
      {'visibility': 'hide', 'slug': 'Z.first', 'display_name': 7},
      {
        ..._listed('Z.first'),
        'display_name': label,
        'description': session.registration.subject,
        'owned_by': session.registration.email,
      },
      {'visibility': 'future-visibility'},
      {..._listed('a'), 'display_name': null},
      _listed('A'),
    ]);
    expect(snapshot.models.map((m) => m.modelId), ['Z.first', 'a', 'A']);
    expect(snapshot.models.map((m) => m.displayName), [label, null, null]);
    expect(snapshot.models.every((m) => m.description == null), isTrue);
  });

  test('only four exact IDs have documented, ordered effort sets', () {
    const five = ['low', 'medium', 'high', 'xhigh', 'max'];
    const six = ['none', ...five];
    const expected = <String, List<String>?>{
      'gpt-6.2-sol': five,
      'gpt-6.2-astra': five,
      'gpt-6.1-terra': six,
      'gpt-6-luna': six,
      'gpt-6.2-sol-latest': null,
      'gpt-6.2-astra-2099-01-01': null,
      'GPT-6.2-sol': null,
      'gpt-5.4': null, // API-key route hints are not SIWC metadata.
      'unfamiliar': null,
    };
    final result = project([
      for (final id in expected.keys)
        {
          ..._listed(id),
          'supported_reasoning_levels': [
            {'effort': 'minimal'},
          ],
          'supportedReasoningEfforts': {'values': <String>[]},
          'default_reasoning_level': 'none',
        },
    ]);
    expect(result.models.map((m) => m.modelId), expected.keys);
    for (final row in result.models) {
      expect(row.supportedReasoningEfforts?.values, expected[row.modelId]);
    }
  });

  test('valid empty observation is distinct from unsuccessful selection', () {
    for (final rows in <List<Object?>>[
      [],
      [
        {'visibility': 'hide', 'slug': 'gpt-6.2-sol'},
        {'visibility': 'LIST'},
      ],
    ]) {
      final result = project(rows);
      expect(result.models, isEmpty);
      expect(
        () => selectSiwcCatalogModel(result),
        throwsA(SiwcFailure.unsupported),
      );
    }
  });

  test(
    'selection is exact; preference applies only without an explicit model',
    () {
      final catalog = project([_listed('z'), _listed('a')]);
      expect(selectSiwcCatalogModel(catalog), 'z');
      expect(
        selectSiwcCatalogModel(catalog, preferredModel: 'not-listed'),
        'z',
      );
      expect(selectSiwcCatalogModel(catalog, preferredModel: 'a'), 'a');
      expect(
        selectSiwcCatalogModel(catalog, model: 'z', preferredModel: 'a'),
        'z',
      );
      final diagnostics = <String>[];
      expect(
        () => selectSiwcCatalogModel(
          catalog,
          model: 'Z',
          preferredModel: 'a',
          onDiagnostic: diagnostics.add,
        ),
        throwsA(SiwcFailure.unsupported),
      );
      expect(
        diagnostics.single,
        'Probe: stage=selection condition=requested-model-not-visible',
      );
    },
  );

  test('rejects malformed entries, envelopes and duplicate visible IDs', () {
    for (final catalog in <Map<String, dynamic>>[
      {},
      {'models': null},
      {'models': <String, Object?>{}},
      {
        'models': <Object?>[],
        'error': {'message': 'private rejection'},
      },
      {
        'object': 'list',
        'data': [
          {'object': 'model', 'id': 'api-key-model'},
        ],
      },
      for (final row in [
        null,
        12,
        {'slug': 'a'},
        {'visibility': false, 'slug': 'a'},
        {'visibility': '   ', 'slug': 'a'},
        {'visibility': 'list', 'display_name': 'a', 'id': 'a'},
        _listed(null),
        _listed(10),
        _listed('x' * 129),
        _listed('id\n'),
        _listed(' padded '),
        _listed('duplicate'),
      ])
        {
          'models': [_listed('duplicate'), row],
        },
    ]) {
      expect(
        () => projectSiwcCatalog(catalog, session),
        throwsA(SiwcFailure.malformedResponse),
      );
    }
  });

  test('present invalid optional labels reject rather than rewrite', () {
    for (final name in [
      1,
      <Object?>[],
      '',
      '  ',
      'newline\n',
      'null\u0000',
      'control\u0085',
      'bidi\u202e',
      'line\u2028',
      '\ud800',
      '\u{1f642}' * (modelCatalogMaxDisplayNameLength ~/ 2) + 'x',
    ]) {
      expect(
        () => project([
          {..._listed('a'), 'display_name': name},
        ]),
        throwsA(SiwcFailure.malformedResponse),
      );
    }
  });

  test('count bound includes hidden rows; maximum valid strings preserved', () {
    final name = '\u{1f642}' * (modelCatalogMaxDisplayNameLength ~/ 2);
    final id = 'x' * 128;
    final full = [
      for (var i = 1; i < modelCatalogMaxModels; i++) _listed('model-$i'),
      {..._listed(id), 'display_name': name},
    ];
    final result = project(full);
    expect(result.models, hasLength(modelCatalogMaxModels));
    expect(result.models.last.modelId, id);
    expect(result.models.last.displayName, name);
    expect(
      () => project([...full, _listed('extra')]),
      throwsA(SiwcFailure.malformedResponse),
    );
    expect(
      () => project(
        List.filled(modelCatalogMaxModels + 1, {'visibility': 'hide'}),
      ),
      throwsA(SiwcFailure.malformedResponse),
    );
  });

  test(
    'reflected session values cannot escape via slugs, labels or diagnostics',
    () {
      for (final secret in [
        session.accessToken!,
        session.refreshToken!,
        session.idToken,
        session.registration.clientId,
        session.registration.hostId,
        session.registration.subject,
        session.registration.email!,
        'nonce-example',
      ]) {
        for (final field in ['slug', 'display_name']) {
          final diagnostics = <String>[];
          SiwcFailure? failure;
          try {
            projectSiwcCatalog(
              {
                'models': [
                  _listed('safe'),
                  {..._listed('other'), field: 'prefix-$secret'},
                ],
              },
              session,
              onDiagnostic: diagnostics.add,
            );
          } on SiwcFailure catch (e) {
            failure = e;
          } catch (_) {
            fail('Unclassified catalog failure'); // Never print reflected data.
          }
          expect(failure, SiwcFailure.malformedResponse);
          expect(diagnostics.length, 1);
          expect(session.containsPrivateValue(diagnostics.single), isFalse);
          expect(diagnostics.single.contains('index=1'), isTrue);
        }
      }
    },
  );
}
