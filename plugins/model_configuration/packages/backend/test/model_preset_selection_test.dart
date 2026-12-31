import 'dart:async';

import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:model_configuration_backend/model_configuration_backend.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:test/test.dart';

void main() {
  late _Storage storage;
  late _Catalog catalog;
  late ModelPresetSelectionBackend selection;
  setUp(() {
    storage = _Storage();
    catalog = _Catalog();
    selection = ModelPresetSelectionBackend(storage, catalog);
  });
  test('absent selection reads no catalog and creates no row', () async {
    final empty = await selection.readSessionSelection('session');
    expect(
      (empty.sessionId, empty.selectedPresetId, empty.revision),
      ('session', null, 0),
    );
    expect(catalog.reads, 0);
    expect(storage.writes, isEmpty);
  });

  group('automatic resolution', () {
    Future<ModelPresetSelectionResolution> resolve() =>
        selection.resolveSessionSelection('session');

    test(
      'orders full trimmed names then IDs without changing the raw observation',
      () async {
        final prefix = 'Long' * 100;
        final presets = [
          _preset('a', 'alpha'),
          _preset('b', '${prefix}Z'),
          _preset('c', '   '),
          _preset('d', 'beta'),
          _preset('e', ' ${prefix}A '),
          _preset('y', ' Alpha  '),
          _preset('z', 'Alpha'),
        ];
        catalog.result = ModelPresetCatalogSnapshot(
          presets: presets,
          isComplete: true,
        );
        final result = await resolve();
        expect(result.isComplete, isTrue);
        expect(result.choices.map((c) => c.presetId), [
          'y',
          'z',
          'e',
          'b',
          'a',
          'd',
          'c',
        ]);
        expect(result.choices.first.name, ' Alpha  ');
        expect(result.choices[2].name, ' ${prefix}A ');
        expect(catalog.result!.presets, presets);
        expect(
          (result.selection.selectedPresetId, result.selection.revision),
          ('y', 1),
        );
        expect(storage.writes.single.parameters, {
          ':session': 'session',
          ':preset': 'y',
          ':next': 1,
        });
        expect(storage.queries, 1);
        expect(catalog.reads, 1);
      },
    );

    test(
      'null, deleted and empty choices change only when necessary',
      () async {
        for (final (stored, revision, visible, expected) in [
          (null, 0, false, null),
          (null, 3, false, null),
          (null, 3, true, 'work'),
          ('deleted', 4, true, 'work'),
          ('deleted', 4, false, null),
          ('work', 5, true, 'work'),
        ]) {
          storage.rows = [if (revision > 0) _row(stored, revision)];
          catalog.result = _snapshot(complete: true, visible: visible);
          final before = storage.writes.length;
          final result = await resolve();
          final changed = stored != expected;
          final next = changed ? revision + 1 : revision;
          expect(
            (result.selection.selectedPresetId, result.selection.revision),
            (expected, next),
          );
          if (changed) {
            expect(storage.writes.last.parameters, {
              ':session': 'session',
              ':preset': expected,
              ':next': next,
              ':expected': revision,
            });
          }
          storage.rows = [if (next > 0) _row(expected, next)];
          expect((await resolve()).selection.revision, next);
          expect(storage.writes.length, changed ? before + 1 : before);
        }
        expect(catalog.reads, 12);
        expect(storage.queries, 12);
      },
    );

    test(
      'retains the ID but observes renames, earlier insertions and exact target edits',
      () async {
        storage.rows = [_row('saved', 3)];
        final targets = [
          ('dev.offline.personal', _exactModel, null),
          ('dev.offline.work', _exactModel, 'none'),
          ('dev.offline.work', ' Other/Model:1 ', 'max'),
        ];
        for (final (index, (provider, model, effort)) in targets.indexed) {
          final saved = _preset(
            'saved',
            'Renamed $index',
            provider: provider,
            model: model,
            effort: effort,
          );
          catalog.result = ModelPresetCatalogSnapshot(
            presets: [if (index > 0) _preset('earlier', 'A'), saved],
            isComplete: true,
          );
          final result = await resolve();
          expect(
            (result.selection.selectedPresetId, result.selection.revision),
            ('saved', 3),
          );
          final selected = result.choices.last;
          expect(selected.presetId, 'saved');
          expect(selected.name, saved.name);
          expect((
            selected.model.providerId,
            selected.model.modelId,
            selected.reasoningEffort,
          ), targets[index]);
          expect(catalog.reads, index + 1);
        }
        expect(storage.writes, isEmpty);
      },
    );

    test(
      'partial catalogs never write, including for null or omitted selections',
      () async {
        for (final visible in [true, false]) {
          catalog.result = _snapshot(complete: false, visible: visible);
          for (final (stored, revision) in [
            (null, 0),
            (null, 2),
            ('gone', 3),
            ('work', 4),
          ]) {
            storage.rows = [if (revision > 0) _row(stored, revision)];
            final result = await resolve();
            expect(result.isComplete, isFalse);
            expect(result.choices.map((c) => c.presetId), [
              if (visible) 'work',
            ]);
            expect(
              (result.selection.selectedPresetId, result.selection.revision),
              (stored, revision),
            );
          }
        }
        expect(storage.writes, isEmpty);
      },
    );

    test(
      'failed, duplicate or invalid observations fail before any change',
      () async {
        storage.rows = [_row('gone', 7)];
        for (final error in [
          const ModelPresetCatalogFailure(
            code: 'invalid_observation',
            message: 'private',
          ),
          StateError('private catalog error'),
        ]) {
          catalog.failure = error;
          await expectLater(
            resolve(),
            throwsA(_failure('catalog_unavailable')),
          );
        }
        catalog.failure = null;
        for (final complete in [true, false]) {
          for (final invalid in [
            _preset('a', 'Duplicate'),
            _preset('b', 'Bad', provider: 'private'),
            _preset('b', 'Bad', model: '  '),
            _preset('b', 'Bad', model: 'private\x7fmodel'),
          ]) {
            catalog.result = ModelPresetCatalogSnapshot(
              presets: [_preset('a', 'A'), invalid],
              isComplete: complete,
            );
            await expectLater(
              resolve(),
              throwsA(_failure('catalog_unavailable')),
            );
          }
        }
        expect(storage.writes, isEmpty);
        expect(
          (await selection.readSessionSelection('session')).selectedPresetId,
          'gone',
        );
      },
    );

    test('exhaustion only blocks required changes', () async {
      const max = ModelPresetSelectionLimits.maxRevision;
      for (final visible in [true, false]) {
        catalog.result = _snapshot(complete: true, visible: visible);
        storage.rows = [_row(visible ? 'work' : null, max)];
        expect((await resolve()).selection.revision, max);
        storage.rows = [_row(visible ? null : 'gone', max)];
        await expectLater(resolve(), throwsA(_failure('revision_exhausted')));
      }
      expect(storage.writes, isEmpty);
    });

    for (final lostReply in [false, true]) {
      test(
        'same Session waits for ${lostReply ? 'lost reply' : 'commit'} then reads afresh; other Sessions proceed',
        () async {
          catalog.result = _snapshot(complete: true, visible: true);
          final entered = Completer<void>();
          final ack = Completer<void>();
          storage.commit = () {
            entered.complete();
            return ack.future;
          };
          final first = resolve();
          final failed = lostReply
              ? expectLater(first, throwsA(_failure('outcome_uncertain')))
              : null;
          await entered.future;
          final second = resolve();
          final third = resolve();
          catalog.result = _snapshot(complete: true);
          final other = await selection.resolveSessionSelection('other');
          expect(other.selection.sessionId, 'other');
          expect(other.selection.revision, 0);
          expect(storage.readSessions, ['session', 'other']);
          expect(catalog.reads, 2);
          storage.rows = [_row('work', 1)];
          catalog.result = ModelPresetCatalogSnapshot(
            presets: [_preset('work', 'Edited', effort: 'high')],
            isComplete: true,
          );
          if (failed != null) {
            ack.completeError(StateError('private lost reply'));
            await failed;
          } else {
            ack.complete();
            expect((await first).choices.single.name, 'Editable');
          }
          for (final pending in [second, third]) {
            final result = await pending;
            expect(
              (result.selection.selectedPresetId, result.selection.revision),
              ('work', 1),
            );
            expect(result.choices.single.reasoningEffort, 'high');
          }
          expect(storage.readSessions, [
            'session',
            'other',
            'session',
            'session',
          ]);
          expect(catalog.reads, 4);
          expect(storage.writes, hasLength(1));
        },
      );
    }

    test(
      'an explicit update and raw reads bypass an automatic write in flight',
      () async {
        catalog.result = _snapshot(complete: true, visible: true);
        final entered = Completer<void>();
        final ack = Completer<void>();
        storage.commit = () {
          entered.complete();
          return ack.future;
        };
        final failed = expectLater(
          resolve(),
          throwsA(_failure('outcome_uncertain')),
        );
        await entered.future;
        expect((await selection.readSessionSelection('session')).revision, 0);
        storage.commit = () async => storage.rows = [_row(null, 1)];
        await selection.updateSessionSelection('session', null, 0);
        ack.completeError(StateError('private CAS failure'));
        await failed;
        expect(storage.queries, 3);
        final stored = await selection.readSessionSelection('session');
        expect((stored.selectedPresetId, stored.revision), (null, 1));
        expect(storage.writes.map((s) => s.parameters[':preset']), [
          'work',
          null,
        ]);
        expect(catalog.reads, 1);
      },
    );
  });

  test(
    'validate request and stored identity before catalog or mutation',
    () async {
      for (final (session, id, revision) in [
        ('', null, 0),
        (' session', null, 0),
        ('session', 'con', 0),
        ('session', null, -1),
        ('session', null, 2147483648),
      ]) {
        await expectLater(
          selection.updateSessionSelection(session, id, revision),
          throwsA(_failure('invalid_request')),
        );
      }
      expect(storage.queries, 0);
      await expectLater(
        selection.readSessionSelection('unknown'),
        throwsA(_failure('storage_unavailable')),
      );
      await expectLater(
        selection.resolveSessionSelection(' session'),
        throwsA(_failure('invalid_request')),
      );
      await expectLater(
        selection.resolveSessionSelection('unknown'),
        throwsA(_failure('storage_unavailable')),
      );
      final valid = _row(null, 1).values;
      for (final rows in [
        [_row(null, 1), _row(null, 1)],
        for (final values in [
          {...valid, 'session_id': 'wrong'},
          {...valid}..remove('selected_preset_id'),
          {...valid, 'selected_preset_id': '../private'},
          {...valid, 'selected_preset_id': 12},
          {...valid, 'revision': 0},
          {...valid, 'revision': '1'},
          {...valid, 'revision': 2147483648},
          {...valid, 'extra': 1},
        ])
          [RelationalRow(values: values)],
      ]) {
        storage.rows = rows;
        await expectLater(
          selection.readSessionSelection('session'),
          throwsA(_failure('corrupt_state')),
        );
        await expectLater(
          selection.resolveSessionSelection('session'),
          throwsA(_failure('corrupt_state')),
        );
        await expectLater(
          selection.updateSessionSelection('session', null, 1),
          throwsA(_failure('corrupt_state')),
        );
      }
      expect(catalog.reads, 0);
      expect(storage.writes, isEmpty);
    },
  );

  test(
    'non-null writes need positive evidence and store only ID and revision',
    () async {
      for (final complete in [true, false]) {
        catalog.result = _snapshot(complete: complete);
        await expectLater(
          selection.updateSessionSelection('session', 'work', 0),
          throwsA(
            _failure(complete ? 'preset_not_found' : 'catalog_incomplete'),
          ),
        );
      }
      catalog.result = null;
      await expectLater(
        selection.updateSessionSelection('session', 'work', 0),
        throwsA(_failure('catalog_unavailable')),
      );
      expect(storage.writes, isEmpty);
      catalog.result = _snapshot(complete: false, visible: true);
      final first = await selection.updateSessionSelection(
        'session',
        'work',
        0,
      );
      expect((first.selectedPresetId, first.revision), ('work', 1));
      final insert = storage.writes.single;
      expect(insert.sql, contains('INSERT INTO adele_model_preset_selections'));
      expect(insert.parameters, {
        ':session': 'session',
        ':preset': 'work',
        ':next': 1,
      });
      storage.rows = [_row('work', 1)];
      catalog.result = _snapshot(complete: true);
      expect(
        (await selection.readSessionSelection('session')).selectedPresetId,
        'work',
      );
      await expectLater(
        selection.updateSessionSelection('session', 'work', 1),
        throwsA(_failure('preset_not_found')),
      );
      catalog.result = _snapshot(complete: true, visible: true);
      expect(
        (await selection.updateSessionSelection('session', 'work', 1)).revision,
        2,
      );
      final update = storage.writes.last;
      expect(
        update.sql,
        contains('WHERE session_id = :session AND revision = :expected'),
      );
      expect(update.parameters, {
        ':session': 'session',
        ':preset': 'work',
        ':next': 2,
        ':expected': 1,
      });
    },
  );

  test(
    'clears, stale revisions and exhausted revisions need no catalog',
    () async {
      catalog.result = null;
      for (final (id, revision) in [(null, 0), ('work', 1), (null, 2)]) {
        storage.rows = [if (revision > 0) _row(id, revision)];
        final cleared = await selection.updateSessionSelection(
          'session',
          null,
          revision,
        );
        expect(
          (cleared.selectedPresetId, cleared.revision),
          (null, revision + 1),
        );
        expect(storage.writes.last.parameters[':preset'], isNull);
      }
      storage.rows = [_row(null, ModelPresetSelectionLimits.maxRevision)];
      await expectLater(
        selection.updateSessionSelection('session', 'work', 2),
        throwsA(_failure('stale_revision')),
      );
      await expectLater(
        selection.updateSessionSelection(
          'session',
          'work',
          ModelPresetSelectionLimits.maxRevision,
        ),
        throwsA(_failure('revision_exhausted')),
      );
      expect(catalog.reads, 0);
      expect(storage.writes, hasLength(3));
    },
  );

  test(
    'overlapping writes use independent conditional transactions and acknowledgments',
    () async {
      storage.rows = [_row(null, 3)];
      final both = Completer<void>();
      final acks = <Completer<void>>[];
      storage.commit = () {
        final ack = Completer<void>();
        acks.add(ack);
        if (acks.length == 2) both.complete();
        return ack.future;
      };
      final a = selection.updateSessionSelection('session', null, 3);
      final b = selection.updateSessionSelection('session', null, 3);
      final rejected = expectLater(b, throwsA(_failure('outcome_uncertain')));
      await both.future;
      expect(storage.writes.map((s) => s.parameters[':expected']), [3, 3]);
      acks.last.completeError(StateError('CAS failure /private/path'));
      acks.first.complete();
      expect((await a).revision, 4);
      await rejected;
      expect(storage.queries, 2);
      expect(storage.writes, hasLength(2));
    },
  );

  test(
    'Run capture fails on an unacknowledged automatic write without retry',
    () async {
      catalog.result = _snapshot(complete: true, visible: true);
      storage.commit = () async {
        storage.rows = [_row('work', 1)];
        throw StateError('Lost acknowledgment /private/path');
      };
      final capture = ModelPresetRunPreferenceBackend(selection);
      await expectLater(
        capture.captureRun('session', 'run'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'safe diagnostic',
            'Model Preset selection could not be resolved.',
          ),
        ),
      );
      expect(storage.queries, 1);
      expect(storage.writes, hasLength(1));
      expect(catalog.reads, 1);
      expect(
        (await selection.readSessionSelection('session')).selectedPresetId,
        'work',
      );
    },
  );

  test(
    'lost commit reply is uncertain even when next explicit read sees the change',
    () async {
      storage.commit = () async {
        storage.rows = [_row(null, 1)];
        throw StateError('Lost acknowledgment /private/path');
      };
      await expectLater(
        selection.updateSessionSelection('session', null, 0),
        throwsA(_failure('outcome_uncertain')),
      );
      expect(storage.queries, 1);
      expect((await selection.readSessionSelection('session')).revision, 1);
      expect(storage.writes, hasLength(1));
    },
  );
}

RelationalRow _row(String? id, int revision) => RelationalRow(
  values: {
    'session_id': 'session',
    'selected_preset_id': id,
    'revision': revision,
  },
);
Matcher _failure(String code) => isA<ModelPresetSelectionFailure>()
    .having((f) => f.code, 'code', code)
    .having((f) => f.message, 'message', isNot(contains('private')))
    .having((f) => f.details, 'details', isEmpty);

const _exactModel = r'  Org/Model.v2+Fine:Tuned@β$  ';

ModelPresetDefinition _preset(
  String id,
  String name, {
  String provider = 'dev.offline.personal',
  String model = _exactModel,
  String? effort,
}) => ModelPresetDefinition(
  presetId: id,
  name: name,
  description: 'private',
  model: ModelPresetModelReference(providerId: provider, modelId: model),
  reasoningEffort: effort,
);

ModelPresetCatalogSnapshot _snapshot({
  required bool complete,
  bool visible = false,
}) => ModelPresetCatalogSnapshot(
  presets: [if (visible) _preset('work', 'Editable')],
  isComplete: complete,
);

final class _Catalog implements ModelPresetCatalogService {
  int reads = 0;
  ModelPresetCatalogSnapshot? result;
  Object? failure;
  @override
  Future<ModelPresetCatalogSnapshot> readPresets() async {
    reads++;
    if (failure case final error?) throw error;
    return result ??
        (throw const ModelPresetCatalogFailure(
          code: 'unavailable',
          message: 'Unavailable.',
        ));
  }
}

// Scripts host observations and acknowledgments; the AOT suite exercises SQLite.
final class _Storage implements ProjectStorageService {
  List<RelationalRow> rows = [];
  final readSessions = <String>[];
  int get queries => readSessions.length;
  final writes = <RelationalStatement>[];
  Future<void> Function() commit = () async {};

  @override
  Future<void> ensureSchemaForSession(
    String sessionId,
    List<String> migrations,
    ProjectStorageAccessMode accessMode,
  ) async {
    if (sessionId != 'session' && sessionId != 'other') {
      throw StateError('Unknown Session /private/path');
    }
    expect(accessMode, ProjectStorageAccessMode.durableOrTemporary);
    expect(
      migrations.single,
      contains('REFERENCES adele_product_sessions(id)'),
    );
  }

  @override
  Future<List<RelationalRow>> queryForSession(
    String sessionId,
    String sql,
    Map<String, Object?> parameters,
    ProjectStorageAccessMode accessMode,
  ) async {
    expect(parameters, {':session': sessionId});
    expect(accessMode, ProjectStorageAccessMode.durableOrTemporary);
    readSessions.add(sessionId);
    return sessionId == 'other' ? [] : rows;
  }

  @override
  Future<void> transactionForSession(
    String sessionId,
    List<RelationalStatement> statements,
    ProjectStorageAccessMode accessMode,
  ) {
    expect(sessionId, 'session');
    expect(accessMode, ProjectStorageAccessMode.durableOrTemporary);
    expect(statements.single.expectedRows, 1);
    writes.add(statements.single);
    return commit();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected storage operation');
}
