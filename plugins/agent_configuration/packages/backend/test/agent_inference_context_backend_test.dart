import 'dart:async';

import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:agent_configuration_backend/agent_configuration_backend.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:test/test.dart';

void main() {
  late _Storage storage;
  late AgentSelectionBackend selection;
  late _Catalog catalog;
  late AgentInferenceContextBackend source;
  setUp(() {
    storage = _Storage();
    catalog = _Catalog();
    selection = AgentSelectionBackend(storage, catalog);
    source = AgentInferenceContextBackend(selection);
  });

  test('no configured Agents contributes nothing without writing', () async {
    expect(await source.captureRun('session', 'run'), isEmpty);
    expect(storage.reads, ['session']);
    expect(storage.writes, isEmpty);
    expect(catalog.reads, 1);
  });

  test(
    'capture defaults a persisted null and reconciles deletion once per Run',
    () async {
      storage.rows['session'] = (null, 7);
      final last = _agent('last', 'Last', name: 'Z');
      catalog.agents = [last, _agent('first', 'First', name: 'A')];
      expect((await source.captureRun('session', '1')).single.text, 'First');
      catalog.agents = [last];
      expect((await source.captureRun('session', '2')).single.text, 'Last');
      catalog.agents = [];
      expect(await source.captureRun('session', '3'), isEmpty);
      expect(storage.writes, [
        ('session', 'first', 8),
        ('session', 'last', 9),
        ('session', null, 10),
      ]);
      expect(catalog.reads, 3);
    },
  );

  test(
    'Run waits for same-Session selector write, not other Sessions',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      storage.beforeWrite = (session) async {
        if (session == 'session') {
          entered.complete();
          await release.future;
        }
      };
      catalog.agents = [_agent('work', 'Original')];
      final selector = selection.resolveSessionSelection('session');
      await entered.future;
      final capture = source.captureRun('session', 'run');
      // The independent Session can resolve while the first transaction is held.
      expect(
        (await selection.resolveSessionSelection(
          'other',
        )).selection.selectedAgentId,
        'work',
      );
      expect(storage.reads, ['session', 'other']);
      expect(catalog.reads, 2);
      catalog.agents = [_agent('work', 'Edited')];
      release.complete();
      expect((await selector).selection.revision, 1);
      expect((await capture).single.text, 'Edited');
      expect(storage.reads, ['session', 'other', 'session']);
      expect(storage.writes, [('session', 'work', 1), ('other', 'work', 1)]);
      expect(catalog.reads, 3);
    },
  );

  test('unconfirmed automatic write fails without fallback or retry', () async {
    catalog.agents = [_agent('work', 'Private instructions')];
    storage.beforeWrite = (_) async => throw StateError('private error');
    await expectLater(source.captureRun('session', 'run'), _failsSafely());
    expect(storage.writes, [('session', 'work', 1)]);
    expect(storage.reads, ['session']);
    expect(catalog.reads, 1);
  });

  test('failed selection read is not empty or cached success', () async {
    catalog.agents = [_agent('work', 'Previous instructions')];
    await source.captureRun('session', 'first');
    storage.unavailable = true;
    await expectLater(source.captureRun('session', 'second'), _failsSafely());
    storage.unavailable = false;
    storage.rows['session'] = ('work', 0);
    await expectLater(source.captureRun('session', 'corrupt'), _failsSafely());
    expect(storage.writes, hasLength(1));
    expect(storage.reads, ['session', 'session', 'session']);
    expect(catalog.reads, 1);
  });

  test(
    'capture resolves the stable ID once, returning only its exact Markdown',
    () async {
      const markdown = '  # Review\r\n\r\n```dart\ncheck();\n```  \n';
      storage.rows['session'] = ('work', 17);
      final other = _agent('other', 'Other instructions', name: 'work');
      catalog.agents = [other, _agent('work', markdown)];
      catalog.complete = false;
      final first = (await source.captureRun('session', 'run')).single;
      expect(
        (first.key, first.text, first.revision),
        ('instructions', markdown, null),
      );

      expect(storage.reads, ['session']);
      expect(storage.writes, isEmpty);
      expect(catalog.reads, 1);
    },
  );

  test('blank instructions are a successful empty contribution', () async {
    storage.rows['session'] = ('work', 17);
    for (final blank in ['', ' \r\n\t ']) {
      catalog.agents = [_agent('work', blank)];
      expect(await source.captureRun('session', 'run'), isEmpty);
    }
    expect(catalog.reads, 2);
  });

  test(
    'partial catalog cannot establish a missing or absent selection',
    () async {
      catalog.complete = false;
      for (final id in [null, 'work']) {
        if (id != null) storage.rows['session'] = (id, 17);
        for (final observed in [false, true]) {
          catalog.agents = [
            if (observed) _agent('other', 'Private', name: 'work'),
          ];
          await expectLater(
            source.captureRun('session', 'run'),
            _failsSafely(
              'Agent selection is unresolved in the incomplete catalog.',
            ),
          );
        }
      }
      expect(catalog.reads, 4);
      expect(storage.writes, isEmpty);
    },
  );

  test('catalog failure does not reuse text or disclose the cause', () async {
    catalog.agents = [_agent('work', 'private Markdown')];
    await source.captureRun('session', 'run');
    catalog.unavailable = true;
    await expectLater(source.captureRun('session', 'run'), _failsSafely());
    expect(catalog.reads, 2);
  });
}

Matcher _failsSafely([
  String message = 'Agent selection could not be resolved.',
]) => throwsA(
  isA<StateError>().having((e) => e.message, 'public message', message),
);

AgentDefinition _agent(
  String id,
  String text, {
  String name = 'Display name',
}) => AgentDefinition(
  id: id,
  name: name,
  instructions: text,
  description: 'Not instructions',
  whenToUse: 'Not instructions either',
);

final class _Storage implements ProjectStorageService {
  bool unavailable = false;
  final rows = <String, (String?, int)>{};
  final reads = <String>[];
  final writes = <(String, String?, int)>[];
  Future<void> Function(String)? beforeWrite;

  @override
  Future<void> ensureSchemaForSession(
    String sessionId,
    List<String> migrations,
    ProjectStorageAccessMode accessMode,
  ) async {}

  @override
  Future<List<RelationalRow>> queryForSession(
    String sessionId,
    String sql,
    Map<String, Object?> parameters,
    ProjectStorageAccessMode accessMode,
  ) async {
    reads.add(sessionId);
    if (unavailable) throw StateError('/private/db: private SQL diagnostic');
    return [
      if (rows[sessionId] case (final id, final revision))
        RelationalRow(
          values: {
            'session_id': sessionId,
            'selected_agent_id': id,
            'revision': revision,
          },
        ),
    ];
  }

  @override
  Future<void> transactionForSession(
    String sessionId,
    List<RelationalStatement> statements,
    ProjectStorageAccessMode accessMode,
  ) async {
    final parameters = statements.single.parameters;
    final id = parameters[':agent'] as String?;
    final next = parameters[':next']! as int;
    writes.add((sessionId, id, next));
    await beforeWrite?.call(sessionId);
    rows[sessionId] = (id, next);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('Unexpected storage call');
}

final class _Catalog implements AgentCatalogService {
  List<AgentDefinition> agents = [];
  bool complete = true;
  bool unavailable = false;
  int reads = 0;

  @override
  Future<AgentCatalogSnapshot> readAgents() async {
    reads++;
    if (unavailable) throw StateError('/private/record.toml: private Markdown');
    return AgentCatalogSnapshot(agents: agents, isComplete: complete);
  }
}
