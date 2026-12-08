import 'dart:async';
import 'dart:io';

import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/presentation_preference_key.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../support/project_provider.dart';
import '../support/selection_sessions.dart';

final _strategy = OrchestrationStrategyId('test.preferences.strategy');
final _key = PresentationPreferenceKey('test.presentation', 'first-choice');
const _table = 'adele_presentation_preferences';

AdeleRuntime _runtime() {
  final runtime = AdeleRuntime();
  addTearDown(runtime.close);
  final provider = TestProjectProvider(runtime.registry);
  addTearDown(provider.close);
  return runtime;
}

Future<Project> _open(AdeleRuntime runtime, Uri source) =>
    runtime.lifecycle.openProject(
      sourceLocation: source,
      provider: runtime.lifecycle.resolveProjectProvider(testProjectProviderId),
    );

void main() {
  test(
    'preference identity uses a bounded semantic namespace and local key',
    () {
      for (final owner in [
        '',
        'local',
        'Test.owner',
        'test..owner',
        'test.${'a' * 251}',
      ]) {
        expect(
          () => PresentationPreferenceKey(owner, 'key'),
          throwsFormatException,
        );
      }
      for (final key in [
        '',
        'A',
        '1a',
        '-a',
        'a-',
        'a--b',
        'a.b',
        'a/b',
        'a b',
        'a\n',
        'a' * 65,
      ]) {
        expect(
          () => PresentationPreferenceKey('test.owner', key),
          throwsFormatException,
        );
      }
      expect(
        PresentationPreferenceKey('test.${'a' * 250}', 'a' * 64).key,
        hasLength(64),
      );
      expect(PresentationPreferenceKey(_key.owner, _key.key), _key);
    },
  );

  group('Session presentation preferences', () {
    late Directory source;
    late AdeleRuntime runtime;
    late SelectionGraph graph;
    late Session session;
    late SessionPresentationPreferences preferences;
    late Database inspection;

    setUp(() async {
      source = Directory.systemTemp.createTempSync('adele-preferences-');
      addTearDown(() => source.deleteSync(recursive: true));
      runtime = _runtime();
      final project = await _open(runtime, source.uri);
      graph = await createSelectionSessions(runtime, project, _strategy);
      session = graph.session;
      preferences = runtime.lifecycle.presentationPreferences;
      inspection = sqlite3.open(
        runtime.lifecycle.databaseForSession(session.id)!.path,
      );
      addTearDown(inspection.close);
    });

    test('stores independent choices and observes only matching commits', () async {
      final projectB = Directory.fromUri(source.uri.resolve('other/'))
        ..createSync();
      final other = await createSelectionSessions(
        runtime,
        await _open(runtime, projectB.uri),
        _strategy,
      );
      final otherKey = PresentationPreferenceKey(_key.owner, 'other-choice');
      final otherOwner = PresentationPreferenceKey(
        'other.presentation',
        _key.key,
      );
      final observed = <int>[];
      final detach = preferences.observe(
        session,
        PresentationPreferenceKey(_key.owner, _key.key),
        () {
          // This independent inspection connection cannot see uncommitted writes.
          observed.add(
            inspection.select(
                  'SELECT value FROM $_table WHERE session_id = ? AND owner_id = ? AND preference_key = ?',
                  [session.id.value, _key.owner, _key.key],
                ).single['value']
                as int,
          );
        },
      );
      expect(preferences.readBool(session, _key), isNull);
      expect(inspection.select('SELECT * FROM $_table'), isEmpty);
      expect(observed, isEmpty);
      preferences.writeBool(session, _key, false);
      expect(preferences.readBool(session, _key), isFalse);
      preferences.writeBool(session, _key, false);
      expect(observed, [0]);
      preferences.writeBool(session, _key, true);
      expect(preferences.readBool(session, _key), isTrue);
      for (final (s, k) in [
        (session, otherKey),
        (session, otherOwner),
        (graph.otherSession, _key),
        (other.session, _key),
      ]) {
        expect(preferences.readBool(s, k), isNull);
        preferences.writeBool(s, k, false);
        expect(preferences.readBool(s, k), isFalse);
      }
      expect(preferences.readBool(session, _key), isTrue);
      expect(inspection.select('SELECT * FROM $_table'), hasLength(4));
      expect(observed, [0, 1]);
      detach();
      detach();
      preferences.writeBool(session, _key, false);
      expect(observed, [0, 1]);
    });

    test(
      'durable reopen retains choices and unrelated Session and plugin rows',
      () async {
        final original = inspection.select(
          'SELECT * FROM adele_product_sessions',
        );
        runtime.lifecycle.databaseForSession(session.id)!.ensurePluginSchema(
          'test.fixture',
          ['CREATE TABLE fixture_data (value TEXT)'],
        );
        inspection.execute("INSERT INTO fixture_data VALUES ('retained')");
        preferences.writeBool(session, _key, false);
        preferences.writeBool(graph.otherSession, _key, true);
        await runtime.close();
        final fresh = _runtime();
        expect((await _open(fresh, source.uri)).id, graph.project.id);
        final reopened = fresh.store.session(session.id)!;
        expect(
          fresh.lifecycle.presentationPreferences.readBool(reopened, _key),
          isFalse,
        );
        expect(
          fresh.lifecycle.presentationPreferences.readBool(
            fresh.store.session(graph.otherSession.id)!,
            _key,
          ),
          isTrue,
        );
        expect(
          fresh.lifecycle.environmentRuntime.currentMaterialization(
            graph.environment.id,
          ),
          isNull,
        );
        expect(
          inspection.select('SELECT * FROM adele_product_sessions'),
          original,
        );
        expect(inspection.select('SELECT * FROM fixture_data'), [
          {'value': 'retained'},
        ]);
      },
    );

    test(
      'unchanged writes skip mutation; failed commit preserves accepted value',
      () {
        var calls = 0;
        preferences.observe(session, _key, () => calls++);
        preferences.writeBool(session, _key, true);
        inspection.execute('''
        CREATE TABLE deferred_probe (id TEXT REFERENCES adele_product_sessions(id) DEFERRABLE INITIALLY DEFERRED);
        CREATE TRIGGER fail_preference_commit AFTER UPDATE ON $_table BEGIN
          INSERT INTO deferred_probe VALUES ('missing');
        END;
      ''');
        preferences.writeBool(session, _key, true);
        expect(
          () => preferences.writeBool(session, _key, false),
          throwsA(isA<SqliteException>()),
        );
        expect(calls, 1);
        expect(preferences.readBool(session, _key), isTrue);
        expect(inspection.select('SELECT * FROM deferred_probe'), isEmpty);
      },
    );

    test(
      'foreign keys, Boolean constraint and malformed reads fail explicitly',
      () {
        final database = runtime.lifecycle.databaseForSession(session.id)!;
        expect(
          () =>
              database.writeBooleanPreference(SessionId('absent'), _key, true),
          throwsA(isA<SqliteException>()),
        );
        preferences.writeBool(session, _key, true);
        expect(
          () => inspection.execute('UPDATE $_table SET value = 2'),
          throwsA(isA<SqliteException>()),
        );
        inspection.execute(
          'PRAGMA ignore_check_constraints = ON; UPDATE $_table SET value = 2',
        );
        var calls = 0;
        preferences.observe(session, _key, () => calls++);
        expect(
          () => preferences.readBool(session, _key),
          throwsFormatException,
        );
        expect(
          () => preferences.writeBool(session, _key, false),
          throwsFormatException,
        );
        expect(
          inspection.select('SELECT value FROM $_table').single['value'],
          2,
        );
        database.close();
        expect(() => preferences.readBool(session, _key), throwsStateError);
        expect(
          () => preferences.writeBool(session, _key, false),
          throwsStateError,
        );
        expect(calls, 0);
      },
    );

    test('rejects missing and noncanonical Sessions for every operation', () {
      for (final id in [session.id, SessionId('absent')]) {
        final invalid = Session(
          id: id,
          taskId: session.taskId,
          strategyId: session.strategyId,
        );
        expect(() => preferences.readBool(invalid, _key), throwsArgumentError);
        expect(
          () => preferences.writeBool(invalid, _key, true),
          throwsArgumentError,
        );
        expect(
          () => preferences.observe(invalid, _key, () {}),
          throwsArgumentError,
        );
      }
      expect(inspection.select('SELECT * FROM $_table'), isEmpty);
    });

    test(
      'volatile preferences reuse temporary storage until lifecycle close',
      () async {
        final project = runtime.lifecycle.createProject(source.uri);
        final volatile = await createSelectionSessions(
          runtime,
          project,
          _strategy,
        );
        final s = volatile.session;
        final detach = preferences.observe(s, _key, () {});
        expect(runtime.lifecycle.existingDatabaseForProject(project), isNull);
        expect(preferences.readBool(s, _key), isNull);
        preferences.writeBool(s, _key, true);
        final database = runtime.lifecycle.databaseForSession(
          s.id,
          accessMode: ProjectStorageAccessMode.durableOrTemporary,
        )!;
        expect(runtime.lifecycle.databaseForSession(s.id), isNull);
        expect(
          database
              .queryPluginRows('SELECT session_id, value FROM $_table', {})
              .single
              .values,
          {'session_id': s.id.value, 'value': 1},
        );
        expect(preferences.readBool(s, _key), isTrue);
        expect(preferences.readBool(volatile.otherSession, _key), isNull);
        expect(inspection.select('SELECT * FROM $_table'), isEmpty);
        final file = File(database.path);
        expect(file.existsSync(), isTrue);
        final closing = runtime.close();
        expect(() => preferences.readBool(s, _key), throwsStateError);
        expect(() => preferences.writeBool(s, _key, false), throwsStateError);
        expect(() => preferences.observe(s, _key, () {}), throwsStateError);
        await closing;
        expect(file.parent.existsSync(), isFalse);
        expect(detach, returnsNormally);
      },
    );

    test(
      'listener failure is isolated; closing during delivery releases remaining observers',
      () async {
        final errors = <Object>[];
        final error = StateError('observer failed');
        runZonedGuarded(
          () => preferences.observe(session, _key, () => throw error),
          (e, _) => errors.add(e),
        );
        late Future<void> closing;
        preferences.observe(session, _key, () => closing = runtime.close());
        var lateCalls = 0;
        preferences.observe(session, _key, () => lateCalls++);
        preferences.writeBool(session, _key, true);
        await closing;
        expect(errors, [same(error)]);
        expect(lateCalls, 0);
        expect(
          inspection.select('SELECT value FROM $_table').single['value'],
          1,
        );
        expect(
          () => preferences.observe(session, _key, () {}),
          throwsStateError,
        );
      },
    );
  });
}
