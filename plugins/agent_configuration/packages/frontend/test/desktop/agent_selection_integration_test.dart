@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/backend_configuration_host.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_inference_context.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_plugin_backend_support/adele_backend_configuration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:agent_configuration_contract/agent_configuration_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../../../../../../app/test/support/agent_selector_installation.dart';
import '../../../../../../app/test/support/gated_project_storage.dart';
import '../../../../../../app/test/support/selection_sessions.dart';
import '../../../../../../tools/backend_artifacts.dart';

const _plugin = agentConfigurationPluginId;
const _instructionsSource = '$_plugin.instructions';
const _projectPlugin = 'dev.adele.plugin.local-directory-project';
const _bound = Duration(seconds: 15);
final _type = RecordTypeId('$_plugin.agent');
final _projectProvider = ProviderId('dev.adele.project.local-directory');
final _strategy = OrchestrationStrategyId('test.agent-selection.strategy');

void main() {
  final repository = Directory.current.parent.parent.parent.parent;
  late Directory installations;
  late File host;
  late String aotRuntime;

  setUpAll(() async {
    final artifacts = await _temporary('agent-selection-aot-');
    installations = Directory('${artifacts.path}/installations');
    host = File('${artifacts.path}/host.aot');
    final dart =
        '${Platform.environment['FLUTTER_ROOT']!}/bin/cache/dart-sdk/bin/dart';
    aotRuntime = File(dart).parent.uri.resolve('dartaotruntime').toFilePath();
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      artifact: host,
      stage: 'agent-selection-host',
    );
    for (final (id, entrypoint) in const [
      (
        _plugin,
        'plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart',
      ),
      (
        _projectPlugin,
        'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
      ),
    ]) {
      final directory = Directory('${installations.path}/$id');
      await compileAotSnapshot(
        dartExecutable: dart,
        workingDirectory: repository,
        entrypoint: entrypoint,
        artifact: File('${directory.path}/backend.aot'),
        stage: 'agent-selection-$id',
      );
      await publishStockPluginInstallation(
        repositoryRoot: repository,
        installationDirectory: directory,
        pluginId: id,
        displayName: id,
        backend: true,
      );
    }
  });

  Future<_Fixture> start({
    ProductIdSource? ids,
    PlatformStorageRoots? roots,
    Directory? selectorInstallations,
  }) async {
    if (roots == null) {
      final temporary = await _temporary('agent-selection-settings-');
      roots = PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${temporary.path}/config',
        localStateRoot: '${temporary.path}/state',
        localDataRoot: '${temporary.path}/data',
        cacheRoot: '${temporary.path}/cache',
      );
    }
    final fixture = _Fixture(roots, ids: ids);
    addTearDown(fixture.close);
    await fixture.bootstrap.start(
      installationRoot: (selectorInstallations ?? installations).path,
      dartaotruntimeExecutable: aotRuntime,
      hostArtifactPath: host.path,
      startupArguments: const {},
    );
    expect(fixture.bootstrap.state, ApplicationPluginState.ready);
    expect(fixture.bootstrap.failure, isNull);
    expect(fixture.bootstrap.catalog!.issues, isEmpty);
    expect(fixture.bootstrap.backends, hasLength(2));
    for (final backend in fixture.bootstrap.backends) {
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
    final backend = fixture.bootstrap.backends.singleWhere(
      (backend) => backend.installation.metadata.id.value == _plugin,
    );
    expect(
      backend.installation.frontend,
      selectorInstallations == null ? isNull : isNotNull,
    );
    expect(backend.installation.backendConsumedRecordTypes, [_type]);
    expect(backend.installation.backendConsumedCredentialSlots, isEmpty);
    expect(backend.installation.backendConsumedCapabilities, isEmpty);
    fixture.agent = backend.connection!;
    _expectSourceExposure(fixture.agent);
    final binding = fixture.runtime.extensions
        .discover(inferenceContextSources)
        .single;
    expect(binding.id.value, _instructionsSource);
    expect(binding.value.failureMode, InferenceContextFailureMode.required);
    expect(binding.value.captureRun, isNotNull);
    expect(backend.extensionOrigin(binding)!.connection, same(fixture.agent));
    expect(fixture.recordReads, 0);
    return fixture;
  }

  test('durable selections survive replacement and reopen without a Run', () async {
    final source = await _temporary('agent-selection-project-');
    final fixture = await start();
    final graph = await fixture.createGraph(source);
    final session = graph.session.id.value;
    final other = graph.otherSession.id.value;
    final core = _inspect(source, _coreRows);
    final reviewer = await fixture.createAgent('reviewer');
    await fixture.createAgent('writer');
    final client = fixture.client;
    expect(_fields(await client.readSessionSelection(session)), (
      session,
      null,
      0,
    ));
    expect(_fields(await client.readSessionSelection(other)), (other, null, 0));
    expect(_inspect(source, _selectionRows), isEmpty);
    expect(
      fixture.recordReads,
      0,
      reason: 'Reading selection does not read Agents.',
    );

    final selected = await client.updateSessionSelection(
      session,
      'reviewer',
      0,
    );
    expect(_fields(selected), (session, 'reviewer', 1));
    expect(_fields(await client.readSessionSelection(other)), (other, null, 0));
    final sibling = await client.updateSessionSelection(other, 'writer', 0);
    expect(_fields(sibling), (other, 'writer', 1));
    await fixture.settings.updateRecord(reviewer, {
      'name': 'Renamed reviewer',
      'instructions': 'Changed instructions do not replace a Session strategy.',
    });
    expect(
      _fields(await client.readSessionSelection(session)),
      _fields(selected),
    );
    final rows = _inspect(source, _selectionRows);
    expect(rows, hasLength(2));
    await expectLater(
      client.updateSessionSelection(session, 'writer', 0),
      _failure('stale_revision'),
    );
    expect(_inspect(source, _selectionRows), rows);
    expect(_inspect(source, _coreRows), core);
    _expectNoExecution(fixture.runtime, graph);
    expect(
      _inspect(
        source,
        (db) => _rows(
          db,
          "SELECT owner_id, version FROM adele_schema_versions WHERE owner_id = '$_plugin'",
        ),
      ),
      [
        {'owner_id': _plugin, 'version': 1},
      ],
    );
    final foreignKey = _inspect(
      source,
      (db) => _rows(db, 'PRAGMA foreign_key_list(adele_agent_selections)'),
    ).single;
    expect(foreignKey['table'], 'adele_product_sessions');
    expect(foreignKey['from'], 'session_id');
    expect(foreignKey['to'], 'id');

    final oldConnection = fixture.agent;
    await fixture.replaceAgent();
    expect(oldConnection.isClosed, isTrue);
    expect(fixture.bootstrap.host!.isClosed, isFalse);
    await expectLater(
      client.readSessionSelection(session),
      throwsA(isA<PluginConnectionClosed>()),
    );
    expect(
      _fields(await fixture.client.readSessionSelection(session)),
      _fields(selected),
    );
    expect(
      _fields(await fixture.client.readSessionSelection(other)),
      _fields(sibling),
    );
    expect(_inspect(source, _selectionRows), rows);
    await fixture.close();

    final ids = _NoAllocationIds();
    final fresh = await start(ids: ids, roots: fixture.roots);
    // A durable row is not sufficient authority before its Project is published.
    await expectLater(
      fresh.client.readSessionSelection(session),
      _failure('storage_unavailable'),
    );
    final reopened = await fresh.openProject(source);
    expect(reopened.id, graph.project.id);
    expect(reopened, isNot(same(graph.project)));
    expect(
      fresh.runtime.store.session(graph.session.id),
      isNot(same(graph.session)),
    );
    expect(
      _fields(await fresh.client.readSessionSelection(session)),
      _fields(selected),
    );
    expect(
      _fields(await fresh.client.readSessionSelection(other)),
      _fields(sibling),
    );
    expect(ids.calls, 0);
    expect(
      fresh.runtime.lifecycle.environmentRuntime.currentMaterialization(
        graph.environment.id,
      ),
      isNull,
    );
    expect(_inspect(source, _coreRows), core);
    expect(_inspect(source, _selectionRows), rows);
    _expectNoExecution(fresh.runtime, graph);
  });

  test(
    'resolution persists independent Session choices and reconciles deletion',
    () async {
      final source = await _temporary('agent-selection-resolution-');
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      final other = graph.otherSession.id.value;
      final core = _inspect(source, _coreRows);
      final client = fixture.client;
      final empty = await client.resolveSessionSelection(session);
      expect(empty.isComplete, isTrue);
      expect(empty.choices, isEmpty);
      expect(_fields(empty.selection), (session, null, 0));
      expect(_inspect(source, _selectionRows), isEmpty);

      final writer = await fixture.createAgent('writer', name: 'Author');
      final reviewer = await fixture.createAgent('reviewer', name: 'Reviewer');
      expect(
        (await fixture.catalog.readAgents()).agents.map((agent) => agent.id),
        ['reviewer', 'writer'],
      );
      final before = fixture.recordReads;
      final initial = await client.resolveSessionSelection(session);
      expect(fixture.recordReads, before + 1);
      expect(initial.choices.map((choice) => (choice.id, choice.name)), [
        ('writer', 'Author'),
        ('reviewer', 'Reviewer'),
      ]);
      expect(_fields(initial.selection), (session, 'writer', 1));
      expect(_inspect(source, _selectionRows).single, {
        'session_id': session,
        'selected_agent_id': 'writer',
        'revision': 1,
      });
      expect(_fields(await client.readSessionSelection(other)), (
        other,
        null,
        0,
      ));
      await client.updateSessionSelection(other, null, 0);
      final earlier = await fixture.createAgent('assistant', name: 'Assistant');
      final sibling = await client.resolveSessionSelection(other);
      expect(_fields(sibling.selection), (other, 'assistant', 2));
      final rows = _inspect(source, _selectionRows);
      await fixture.replaceAgent();
      final fresh = fixture.client;
      expect(
        _fields(await fresh.readSessionSelection(session)),
        _fields(initial.selection),
      );
      expect(
        _fields(await fresh.readSessionSelection(other)),
        _fields(sibling.selection),
      );
      final calls = fixture.probe.calls.length;
      final preserved = await fresh.resolveSessionSelection(session);
      expect(preserved.choices.first.id, 'assistant');
      expect(_fields(preserved.selection), _fields(initial.selection));
      expect(
        fixture.probe.calls.skip(calls),
        isNot(contains(projectStorageServiceTransactionForSessionId)),
      );
      expect(_inspect(source, _selectionRows), rows);

      await fixture.settings.deleteRecord(writer);
      expect(
        _fields(await fresh.readSessionSelection(session)),
        _fields(initial.selection),
      );
      final replaced = await fresh.resolveSessionSelection(session);
      expect(_fields(replaced.selection), (session, 'assistant', 2));
      expect(
        _fields(await fresh.readSessionSelection(session)),
        _fields(replaced.selection),
      );
      await fixture.settings.deleteRecord(reviewer);
      await fixture.settings.deleteRecord(earlier);
      final cleared = await fresh.resolveSessionSelection(session);
      expect(_fields(cleared.selection), (session, null, 3));
      final repeated = await fresh.resolveSessionSelection(session);
      expect(_fields(repeated.selection), _fields(cleared.selection));
      expect(
        _inspect(source, _selectionRows),
        unorderedEquals([
          {'session_id': session, 'selected_agent_id': null, 'revision': 3},
          {
            'session_id': other,
            'selected_agent_id': 'assistant',
            'revision': 2,
          },
        ]),
      );
      expect(_inspect(source, _coreRows), core);
      _expectNoExecution(fixture.runtime, graph);
    },
  );

  test(
    'volatile selections use real SQL for only the Project lifetime',
    () async {
      final source = await _temporary('agent-selection-volatile-');
      final fixture = await start(
        ids: MonotonicProductIdSource(seed: 'volatile-agent'),
      );
      final graph = await fixture.createGraph(source, volatile: true);
      expect(
        fixture.runtime.lifecycle.existingDatabaseForProject(graph.project),
        isNull,
      );
      await fixture.createAgent('reviewer');
      final selected = await fixture.client.updateSessionSelection(
        graph.session.id.value,
        'reviewer',
        0,
      );
      final database = fixture.runtime.lifecycle.existingDatabaseForProject(
        graph.project,
      )!;
      final path = File(database.path);
      expect(path.existsSync(), isTrue);
      expect(path.path, isNot(startsWith(source.path)));
      expect(
        fixture.runtime.lifecycle.databaseForSession(graph.session.id),
        isNull,
      );
      expect(
        database
            .queryPluginRows('SELECT * FROM adele_agent_selections', {})
            .single
            .values,
        {
          'session_id': graph.session.id.value,
          'selected_agent_id': 'reviewer',
          'revision': 1,
        },
      );
      final other = graph.otherSession.id.value;
      final resolved = await fixture.client.resolveSessionSelection(other);
      expect(_fields(resolved.selection), (other, 'reviewer', 1));
      await fixture.replaceAgent();
      expect(
        _fields(await fixture.client.readSessionSelection(other)),
        _fields(resolved.selection),
      );
      expect(
        _fields(
          await fixture.client.readSessionSelection(graph.session.id.value),
        ),
        _fields(selected),
      );
      expect(
        fixture.runtime.lifecycle.existingDatabaseForProject(graph.project),
        same(database),
      );
      _expectNoExecution(fixture.runtime, graph);
      await fixture.close();
      expect(path.existsSync(), isFalse);
      expect(path.parent.existsSync(), isFalse);
      expect(File('${source.path}/.adele/data.db').existsSync(), isFalse);

      final fresh = await start(
        ids: MonotonicProductIdSource(seed: 'volatile-agent'),
      );
      final recreated = await fresh.createGraph(source, volatile: true);
      expect(recreated.project.id, graph.project.id);
      expect(recreated.session.id, graph.session.id);
      expect(
        _fields(
          await fresh.client.readSessionSelection(recreated.session.id.value),
        ),
        (graph.session.id.value, null, 0),
      );
      expect(
        fresh.runtime.lifecycle
            .existingDatabaseForProject(recreated.project)!
            .path,
        isNot(path.path),
      );
      _expectNoExecution(fresh.runtime, recreated);
    },
  );

  test(
    'Settings deletion preserves selection; read and clear need no catalog',
    () async {
      final source = await _temporary('agent-selection-catalog-');
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      final record = await fixture.createAgent('reviewer');
      final catalog = fixture.catalog;
      expect((await catalog.readAgents()).agents.single.id, 'reviewer');
      await fixture.client.updateSessionSelection(session, 'reviewer', 0);
      await fixture.settings.deleteRecord(record);
      expect((await catalog.readAgents()).agents, isEmpty);
      expect(_fields(await fixture.client.readSessionSelection(session)), (
        session,
        'reviewer',
        1,
      ));
      final before = _inspect(source, _selectionRows);
      await expectLater(
        fixture.client.updateSessionSelection(session, 'reviewer', 1),
        _failure('agent_not_found'),
      );
      expect(_inspect(source, _selectionRows), before);

      final agents = Directory('${fixture.roots.configurationRoot}/agents');
      final broken = File('${agents.path}/broken.toml');
      const invalid = 'invalid = [ # private diagnostic';
      await broken.writeAsString(invalid);
      await expectLater(
        fixture.client.updateSessionSelection(session, 'missing', 1),
        _failure('catalog_incomplete'),
      );
      expect(_inspect(source, _selectionRows), before);
      expect(await broken.readAsString(), invalid);
      await fixture.createAgent('writer');
      final unresolved = await fixture.client.resolveSessionSelection(session);
      expect(unresolved.isComplete, isFalse);
      expect(unresolved.choices.single.id, 'writer');
      expect(_fields(unresolved.selection), (session, 'reviewer', 1));
      final other = graph.otherSession.id.value;
      final unselected = await fixture.client.resolveSessionSelection(other);
      expect(unselected.isComplete, isFalse);
      expect(_fields(unselected.selection), (other, null, 0));
      expect(_inspect(source, _selectionRows), before);
      // A valid observed definition remains selectable in a partial catalog.
      expect(
        _fields(
          await fixture.client.updateSessionSelection(session, 'writer', 1),
        ),
        (session, 'writer', 2),
      );
      final present = await fixture.client.resolveSessionSelection(session);
      expect(present.isComplete, isFalse);
      expect(_fields(present.selection), (session, 'writer', 2));
      final partialRows = _inspect(source, _selectionRows);

      await agents.rename('${agents.path}-saved');
      final obstruction = await File(
        agents.path,
      ).writeAsString('private obstruction');
      await expectLater(
        fixture.client.updateSessionSelection(session, 'writer', 2),
        _failure('catalog_unavailable'),
      );
      await expectLater(
        fixture.client.resolveSessionSelection(session),
        _failure('catalog_unavailable'),
      );
      expect(_inspect(source, _selectionRows), partialRows);
      final reads = fixture.recordReads;
      expect(_fields(await fixture.client.readSessionSelection(session)), (
        session,
        'writer',
        2,
      ));
      expect(
        _fields(await fixture.client.updateSessionSelection(session, null, 2)),
        (session, null, 3),
      );
      await expectLater(
        fixture.client.updateSessionSelection(session, null, 2),
        _failure('stale_revision'),
      );
      expect(_fields(await fixture.client.readSessionSelection(session)), (
        session,
        null,
        3,
      ));
      expect(fixture.recordReads, reads);
      expect(await obstruction.readAsString(), 'private obstruction');
      await fixture.replaceAgent();
      expect(_fields(await fixture.client.readSessionSelection(session)), (
        session,
        null,
        3,
      ));
      expect(_inspect(source, _selectionRows).single, {
        'session_id': session,
        'selected_agent_id': null,
        'revision': 3,
      });
      _expectNoExecution(fixture.runtime, graph);
    },
  );

  test(
    'host rejects unknown, unpublished, foreign and unavailable Sessions',
    () async {
      final source = await _temporary('agent-selection-authority-');
      final fixture = await start(
        ids: MonotonicProductIdSource(seed: 'local-agent'),
      );
      final graph = await fixture.createGraph(source);
      final foreignSource = await _temporary('agent-selection-foreign-');
      final foreign = await start(
        ids: MonotonicProductIdSource(seed: 'foreign-agent'),
      );
      final foreignGraph = await foreign.createGraph(foreignSource);
      final unpublished = Session(
        id: SessionId('unpublished-agent-session'),
        taskId: graph.session.taskId,
        strategyId: _strategy,
      );
      final schema = _inspect(
        source,
        (db) => _rows(db, 'SELECT name, sql FROM sqlite_master ORDER BY name'),
      );
      final core = _inspect(source, _coreRows);
      for (final id in [
        'unknown-agent-session',
        unpublished.id.value,
        foreignGraph.session.id.value,
      ]) {
        expect(fixture.runtime.store.session(SessionId(id)), isNull);
        await expectLater(
          fixture.client.readSessionSelection(id),
          _failure('storage_unavailable'),
        );
        await expectLater(
          fixture.client.updateSessionSelection(id, null, 0),
          _failure('storage_unavailable'),
        );
      }
      expect(
        _inspect(
          source,
          (db) =>
              _rows(db, 'SELECT name, sql FROM sqlite_master ORDER BY name'),
        ),
        schema,
      );
      expect(_inspect(source, _coreRows), core);
      expect(fixture.recordReads, 0);
      expect(
        fixture.probe.calls,
        everyElement(projectStorageServiceEnsureSchemaForSessionId),
      );
      await fixture.runtime.lifecycle.close();
      await expectLater(
        fixture.client.readSessionSelection(graph.session.id.value),
        _failure('storage_unavailable'),
      );
      await expectLater(
        fixture.client.updateSessionSelection(graph.session.id.value, null, 0),
        _failure('storage_unavailable'),
      );
      expect(_inspect(source, _coreRows), core);
    },
  );

  test(
    'closed durable storage does not fall back to temporary or cached state',
    () async {
      final source = await _temporary('agent-selection-unavailable-');
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      await fixture.createAgent('reviewer');
      await fixture.client.updateSessionSelection(session, 'reviewer', 0);
      final before = _inspect(source, _selectionRows);
      final database = fixture.runtime.lifecycle.databaseForSession(
        graph.session.id,
      )!;
      database.close();
      await expectLater(
        fixture.client.resolveSessionSelection(session),
        _failure('storage_unavailable'),
      );
      await expectLater(
        fixture.client.readSessionSelection(session),
        _failure('storage_unavailable'),
      );
      await expectLater(
        fixture.client.updateSessionSelection(session, null, 1),
        _failure('storage_unavailable'),
      );
      expect(
        fixture.runtime.lifecycle.existingDatabaseForProject(graph.project),
        same(database),
      );
      expect(_inspect(source, _selectionRows), before);
    },
  );

  for (final (column, value) in <(String, Object)>[
    ('selected_agent_id', '../private-agent'),
    ('revision', 0),
    ('revision', 2147483648),
    ('revision', 'invalid'),
  ]) {
    test('corrupt SQL $column=$value is rejected without repair', () async {
      final source = await _temporary('agent-selection-corrupt-');
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      await fixture.createAgent('reviewer');
      await fixture.client.updateSessionSelection(session, 'reviewer', 0);
      _inspect(source, (db) {
        db.execute('PRAGMA ignore_check_constraints = ON');
        db.execute(
          'UPDATE adele_agent_selections SET $column = ? WHERE session_id = ?',
          [value, session],
        );
      });
      final corrupt = _inspect(source, _selectionRows);
      final core = _inspect(source, _coreRows);
      final before = fixture.probe.calls.length;
      for (var generation = 0; generation < 2; generation++) {
        await expectLater(
          fixture.client.readSessionSelection(session),
          _failure('corrupt_state'),
        );
        await expectLater(
          fixture.client.resolveSessionSelection(session),
          _failure('corrupt_state'),
        );
        await expectLater(
          fixture.client.updateSessionSelection(session, null, 1),
          _failure('corrupt_state'),
        );
        expect(_inspect(source, _selectionRows), corrupt);
        expect(_inspect(source, _coreRows), core);
        if (generation == 0) {
          expect(
            fixture.probe.calls.skip(before),
            isNot(contains(projectStorageServiceTransactionForSessionId)),
          );
          await fixture.replaceAgent();
        }
      }
    });
  }

  for (final (automatic, expectedRevision) in [
    (false, 0),
    (false, 1),
    (true, 0),
    (true, 1),
  ]) {
    test(
      '${automatic ? 'resolution' : 'update'} CAS at revision $expectedRevision cannot overwrite a later commit',
      () async {
        final source = await _temporary('agent-selection-cas-');
        final fixture = await start();
        final graph = await fixture.createGraph(source);
        final session = graph.session.id.value;
        await fixture.createAgent('reviewer');
        await fixture.createAgent('writer');
        await fixture.client.readSessionSelection(session);
        if (expectedRevision == 1) {
          await fixture.client.updateSessionSelection(
            session,
            automatic ? null : 'reviewer',
            0,
          );
        }
        final before = fixture.probe.calls.length;
        final gate = fixture.probe.holdTransaction();
        addTearDown(gate.release);
        final failed = expectLater(
          automatic
              ? fixture.client.resolveSessionSelection(session)
              : fixture.client.updateSessionSelection(
                  session,
                  'writer',
                  expectedRevision,
                ),
          _failure('outcome_uncertain'),
        );
        await gate.entered.future.timeout(_bound);
        // Another authoritative writer wins after the backend's preflight read.
        await ProjectStorageHost(
          lifecycle: fixture.runtime.lifecycle,
          owner: PluginId(_plugin),
          validateAccess: fixture.agent.validateInfrastructureContext,
        ).transactionForSession(session, [
          RelationalStatement(
            sql: expectedRevision == 0
                ? 'INSERT INTO adele_agent_selections (session_id, selected_agent_id, revision) VALUES (:session, NULL, :next)'
                : 'UPDATE adele_agent_selections SET selected_agent_id = NULL, revision = :next WHERE session_id = :session',
            parameters: {':session': session, ':next': expectedRevision + 1},
            expectedRows: 1,
          ),
        ], ProjectStorageAccessMode.durableOrTemporary);
        final committed = _inspect(source, _selectionRows);
        gate.release();
        await gate.settled.future.timeout(_bound);
        await failed.timeout(_bound);
        expect(
          fixture.probe.calls
              .skip(before)
              .where(
                (call) => call == projectStorageServiceTransactionForSessionId,
              ),
          hasLength(1),
        );
        expect(_inspect(source, _selectionRows), committed);
        expect(
          fixture.runtime.lifecycle
              .databaseForSession(graph.session.id)!
              .autocommit,
          isTrue,
        );
        expect(_fields(await fixture.client.readSessionSelection(session)), (
          session,
          null,
          expectedRevision + 1,
        ));
        await expectLater(
          fixture.client.updateSessionSelection(
            session,
            'writer',
            expectedRevision,
          ),
          _failure('stale_revision'),
        );
        expect(
          _fields(
            await fixture.client.updateSessionSelection(
              session,
              'writer',
              expectedRevision + 1,
            ),
          ),
          (session, 'writer', expectedRevision + 2),
        );
      },
    );
  }

  for (final (automatic, afterCommit) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    test(
      '${automatic ? 'resolution' : 'update'}: ${afterCommit ? 'lost commit acknowledgement' : 'retirement before SQL'} never retries and fresh reads reconcile',
      () async {
        final source = await _temporary('agent-selection-ack-');
        final fixture = await start();
        final graph = await fixture.createGraph(source);
        final session = graph.session.id.value;
        await fixture.createAgent('reviewer');
        await fixture.client.readSessionSelection(session);
        final core = _inspect(source, _coreRows);
        final probe = fixture.probe;
        final before = probe.calls.length;
        final gate = probe.holdTransaction(afterCommit: afterCommit);
        addTearDown(gate.release);
        final client = fixture.client;
        final failed = expectLater(
          automatic
              ? client.resolveSessionSelection(session)
              : client.updateSessionSelection(session, 'reviewer', 0),
          _failure('outcome_uncertain'),
        );
        await gate.entered.future.timeout(_bound);
        final durable = _inspect(source, _selectionRows);
        expect(durable, hasLength(afterCommit ? 1 : 0));
        fixture.agent.revokeInfrastructureContext();
        await failed.timeout(_bound);
        gate.release();
        await gate.settled.future.timeout(_bound);
        expect(
          probe.calls
              .skip(before)
              .where(
                (call) => call == projectStorageServiceTransactionForSessionId,
              ),
          hasLength(1),
        );
        await expectLater(
          client.readSessionSelection(session),
          _failure('storage_unavailable'),
        );
        expect(_inspect(source, _selectionRows), durable);
        await fixture.replaceAgent();
        await expectLater(
          client.readSessionSelection(session),
          throwsA(isA<PluginConnectionClosed>()),
        );
        final recovered = await fixture.client.readSessionSelection(session);
        expect(_fields(recovered), (
          session,
          afterCommit ? 'reviewer' : null,
          afterCommit ? 1 : 0,
        ));
        expect(_inspect(source, _selectionRows), durable);
        await fixture.close();
        final fresh = await start(
          ids: _NoAllocationIds(),
          roots: fixture.roots,
        );
        await fresh.openProject(source);
        expect(
          _fields(await fresh.client.readSessionSelection(session)),
          _fields(recovered),
        );
        expect(_inspect(source, _selectionRows), durable);
        expect(_inspect(source, _coreRows), core);
        _expectNoExecution(fresh.runtime, graph);
      },
    );
  }

  group('compiled Agent inference source', () {
    late Directory source;
    late _Fixture fixture;
    late Session session;
    late InferenceContextComposer composer;
    final firstRun = RunId('agent-run');
    final nextRun = RunId('next-agent-run');

    setUp(() async {
      fixture = await start();
      source = await _temporary('agent-inference-project-');
      session = (await fixture.createGraph(source)).session;
      composer = InferenceContextComposer(fixture.runtime.extensions);
    });

    Future<InferenceContextRunCapture> capture(RunId runId) =>
        composer.captureRun(session, runId).timeout(_bound);

    Future<InferenceContextSnapshot> compose(
      RunId runId,
      InferenceContextRunCapture runCapture,
    ) async {
      final recordReads = fixture.recordReads;
      final storageCalls = fixture.probe.calls.length;
      final context = _NoHostServices(session, runId);
      try {
        return await composer
            .compose(
              strategyMaterial: StrategyInferenceMaterial(input: const []),
              sourceContext: context,
              runCapture: runCapture,
            )
            .timeout(_bound);
      } finally {
        expect(
          fixture.recordReads,
          recordReads,
          reason: 'Composition must not reread the catalog.',
        );
        expect(
          fixture.probe.calls,
          hasLength(storageCalls),
          reason: 'Composition must not reread selection.',
        );
        expect(
          context.requests,
          isEmpty,
          reason:
              'Agent instructions require no Environment read or other host invocation service.',
        );
      }
    }

    Future<String> instructions(
      RunId runId,
      InferenceContextRunCapture capture,
    ) async => renderInferenceInstructions(await compose(runId, capture));

    final captureFailure = throwsA(
      isA<InferenceContextSourceFailed>()
          .having((e) => e.sourceId.value, 'source', _instructionsSource)
          .having(
            (e) => e.cause,
            'cause',
            isA<PluginRemoteFailure>()
                .having((e) => e.code, 'code', 'internal_error')
                .having((e) => e.details, 'details', isEmpty),
          ),
    );

    test(
      'persisted Session selection resolves after an external rename',
      () async {
        const markdown = '# Review\n\nCheck the acceptance criteria.';
        await fixture.createAgent(
          'reviewer',
          name: 'Architecture Reviewer',
          instructions: markdown,
        );
        await fixture.createAgent('editor', instructions: 'Edit the wording.');
        await fixture.client.updateSessionSelection(
          session.id.value,
          'reviewer',
          0,
        );
        final rows = _inspect(source, _selectionRows);
        expect(rows.single, {
          'session_id': session.id.value,
          'selected_agent_id': 'reviewer',
          'revision': 1,
        });

        final file = File(
          '${fixture.roots.configurationRoot}/agents/architecture-reviewer.toml',
        );
        expect(await file.readAsString(), contains('recordId = "reviewer"'));
        await file.rename('${file.parent.path}/acceptance-review.toml');

        final observed = await fixture.catalog.readAgents();
        expect(observed.isComplete, isTrue);
        expect(observed.agents.map((agent) => agent.id), [
          'editor',
          'reviewer',
        ]);
        final reads = fixture.recordReads;
        expect(await instructions(firstRun, await capture(firstRun)), markdown);
        expect(fixture.recordReads, reads + 1);
        expect(_inspect(source, _selectionRows), rows);
        expect(await file.exists(), isFalse);
      },
    );

    test(
      'Run capture and selection dispatchers share one initial write',
      () async {
        await fixture.createAgent('reviewer', instructions: 'Review this.');
        final gate = fixture.probe.holdTransaction();
        addTearDown(gate.release);
        final run = capture(firstRun);
        await gate.entered.future.timeout(_bound);
        final resolution = fixture.client.resolveSessionSelection(
          session.id.value,
        );
        // Round-trip through the independent catalog dispatcher on this same
        // connection while capture's INSERT is still held before SQL.
        await fixture.catalog.readAgents().timeout(_bound);
        expect(fixture.probe.calls, [
          projectStorageServiceEnsureSchemaForSessionId,
          projectStorageServiceQueryForSessionId,
          projectStorageServiceTransactionForSessionId,
        ]);
        gate.release();
        final captured = await run;
        expect(_fields((await resolution.timeout(_bound)).selection), (
          session.id.value,
          'reviewer',
          1,
        ));
        expect(await instructions(firstRun, captured), 'Review this.');
        expect(
          fixture.probe.calls.where(
            (c) => c == projectStorageServiceTransactionForSessionId,
          ),
          hasLength(1),
        );
        expect(fixture.recordReads, 3); // Both resolutions plus the round-trip.
      },
    );

    test(
      'Run captures exact instructions once; edits and reselection wait for a new Run',
      () async {
        final firstText =
            '\n# Review\n\n${'```dart\nreturn true;\n```\n' * 64}';
        const secondText = '  Revised reviewer instructions.\n';
        final reviewer = await fixture.createAgent(
          'reviewer',
          instructions: firstText,
        );
        await fixture.createAgent('writer', instructions: 'Write a summary.');
        final reads = fixture.recordReads;
        final before = fixture.probe.calls.length;
        final original = await capture(firstRun);
        expect(fixture.probe.calls.skip(before), [
          projectStorageServiceEnsureSchemaForSessionId,
          projectStorageServiceQueryForSessionId,
          projectStorageServiceTransactionForSessionId,
        ]);
        expect(_inspect(source, _selectionRows).single, {
          'session_id': session.id.value,
          'selected_agent_id': 'reviewer',
          'revision': 1,
        });
        expect(fixture.recordReads, reads + 1);
        final first = await compose(firstRun, original);
        final result = first.sourceResults.single;
        expect(result.sourceId.value, _instructionsSource);
        expect(result.status, InferenceContextSourceStatus.contributed);
        expect(result.materials.single.key, 'instructions');
        expect(result.materials.single.revision, isNull);
        expect(renderInferenceInstructions(first), firstText);

        await fixture.settings.updateRecord(reviewer, {
          'name': 'Renamed reviewer',
          'instructions': secondText,
        });
        expect(await instructions(firstRun, original), firstText);
        final edited = await capture(nextRun);
        expect(await instructions(nextRun, edited), secondText);

        await fixture.client.updateSessionSelection(
          session.id.value,
          'writer',
          1,
        );
        expect(await instructions(firstRun, original), firstText);
        final writerRun = RunId('writer-run');
        expect(
          await instructions(writerRun, await capture(writerRun)),
          'Write a summary.',
        );
      },
    );

    test(
      'capture with no Agent remains empty after a later selection',
      () async {
        final empty = await capture(firstRun);
        expect(fixture.recordReads, 1);
        expect(fixture.probe.calls, [
          projectStorageServiceEnsureSchemaForSessionId,
          projectStorageServiceQueryForSessionId,
        ]);
        expect(_inspect(source, _selectionRows), isEmpty);
        await fixture.createAgent('reviewer');
        await fixture.client.updateSessionSelection(
          session.id.value,
          'reviewer',
          0,
        );
        final first = await compose(firstRun, empty);
        expect(
          first.sourceResults.single.status,
          InferenceContextSourceStatus.empty,
        );
        expect(renderInferenceInstructions(first), isEmpty);
      },
    );

    test(
      'deletion and recreation change fresh capture, not existing Run material',
      () async {
        final reviewer = await fixture.createAgent(
          'reviewer',
          instructions: 'Original reviewer.',
        );
        final writer = await fixture.createAgent(
          'writer',
          instructions: 'Write.',
        );
        await fixture.client.updateSessionSelection(
          session.id.value,
          'reviewer',
          0,
        );
        final selected = _inspect(source, _selectionRows);
        final broken = await File(
          '${fixture.roots.configurationRoot}/agents/broken.toml',
        ).writeAsString('invalid = [');
        final catalog = fixture.catalog;
        expect((await catalog.readAgents()).isComplete, isFalse);
        final original = await capture(firstRun);
        expect(await instructions(firstRun, original), 'Original reviewer.');

        await fixture.settings.deleteRecord(reviewer);
        final observed = await catalog.readAgents();
        expect(observed.isComplete, isFalse);
        expect(observed.agents.map((a) => a.id), ['writer']);
        await expectLater(capture(RunId('missing-partial')), captureFailure);
        expect(_inspect(source, _selectionRows), selected);
        expect(await instructions(firstRun, original), 'Original reviewer.');

        await broken.delete();
        final replacementRun = RunId('replacement');
        final replacement = await capture(replacementRun);
        expect(await instructions(replacementRun, replacement), 'Write.');
        final id = session.id.value;
        expect(_fields(await fixture.client.readSessionSelection(id)), (
          id,
          'writer',
          2,
        ));
        await fixture.settings.deleteRecord(writer);
        final emptyRun = RunId('empty');
        expect(await instructions(emptyRun, await capture(emptyRun)), isEmpty);
        expect(_fields(await fixture.client.readSessionSelection(id)), (
          id,
          null,
          3,
        ));
        expect(await instructions(replacementRun, replacement), 'Write.');
        await fixture.createAgent(
          'reviewer',
          name: 'Restored reviewer',
          instructions: 'Re-created reviewer.',
        );
        expect(
          await instructions(nextRun, await capture(nextRun)),
          'Re-created reviewer.',
        );
        expect(await instructions(firstRun, original), 'Original reviewer.');
      },
    );

    test(
      'catalog and selection read failures abort fresh capture without writes or fallback',
      () async {
        await fixture.createAgent(
          'reviewer',
          instructions: 'Original reviewer.',
        );
        await fixture.client.updateSessionSelection(
          session.id.value,
          'reviewer',
          0,
        );
        final original = await capture(firstRun);
        final rows = _inspect(source, _selectionRows);
        final agents = Directory('${fixture.roots.configurationRoot}/agents');
        await agents.rename('${agents.path}-saved');
        await File(agents.path).writeAsString('private obstruction');
        final reads = fixture.recordReads;
        await expectLater(capture(nextRun), captureFailure);
        expect(fixture.recordReads, reads + 1);
        expect(_inspect(source, _selectionRows), rows);

        fixture.runtime.lifecycle.databaseForSession(session.id)!.close();
        await expectLater(
          capture(RunId('storage-unavailable')),
          captureFailure,
        );
        expect(
          fixture.recordReads,
          reads + 1,
          reason: 'Failed selection must not consult the catalog.',
        );
        expect(_inspect(source, _selectionRows), rows);
        expect(await instructions(firstRun, original), 'Original reviewer.');
      },
    );

    test(
      'retirement preserves captured data; a new Run captures the same-ID replacement',
      () async {
        await fixture.createAgent(
          'first',
          instructions: 'First generation selection.',
        );
        await fixture.createAgent(
          'next',
          instructions: 'Replacement selection.',
        );
        await fixture.client.updateSessionSelection(
          session.id.value,
          'first',
          0,
        );
        final original = fixture.runtime.extensions
            .discover(inferenceContextSources)
            .single;
        final prepared = await capture(firstRun);

        await fixture.agent.close();
        await fixture.agent.terminated.timeout(_bound);
        expect(
          fixture.runtime.extensions.discover(inferenceContextSources),
          isEmpty,
        );
        expect(
          await instructions(firstRun, prepared),
          'First generation selection.',
        );
        await fixture.replaceAgent();
        final replacement = fixture.runtime.extensions
            .discover(inferenceContextSources)
            .single;
        expect(replacement.id, original.id);
        expect(original.validate, throwsA(isA<StaleExtensionBinding>()));

        await fixture.client.updateSessionSelection(
          session.id.value,
          'next',
          1,
        );
        expect(
          await instructions(firstRun, prepared),
          'First generation selection.',
        );
        expect(
          await instructions(nextRun, await capture(nextRun)),
          'Replacement selection.',
        );
      },
    );
  });

  group('compiled Agent selector', () {
    const location = SessionAccessoryLocation.executionConfiguration;
    late Directory withSelector;
    late _Fixture fixture;
    late SelectionGraph graph;
    late ApplicationFrontendBootstrap frontends;
    late Session current;

    setUpAll(() async {
      withSelector = await _temporary('agent-selector-installations-');
      for (final id in [_plugin, _projectPlugin]) {
        final directory = await Directory('${withSelector.path}/$id').create();
        await File(
          '${installations.path}/$id/backend.aot',
        ).copy('${directory.path}/backend.aot');
        if (id == _plugin) {
          await publishAgentSelector(directory, repositoryRoot: repository);
        } else {
          const manifest = 'adele_plugin.installation.json';
          await File(
            '${installations.path}/$id/$manifest',
          ).copy('${directory.path}/$manifest');
        }
      }
    });

    setUp(() async {
      fixture = await start(selectorInstallations: withSelector);
      graph = await fixture.createGraph(
        await _temporary('agent-selector-project-'),
      );
      current = graph.session;
      frontends = ApplicationFrontendBootstrap(
        extensions: fixture.runtime.extensions,
        backends: fixture.bootstrap,
        presentationSettings: () => fixture.settings,
        loadSettings: (catalog) async =>
            PreparedSettingsSnapshot.resolve(catalog),
      );
      addTearDown(frontends.close);
      await frontends.start(fixture.bootstrap.catalog!);
      expect(
        frontends.generations.single.state,
        InstalledFrontendState.active,
        reason: '${frontends.generations.single.failure}',
      );
      final selector = fixture.runtime.extensions
          .discover(sessionAccessoryContributions)
          .single;
      expect(selector.id.value, '$_plugin.selector');
      expect(selector.value.location, location);
    });

    void registerPane({bool placeLocation = true}) {
      final pane = fixture.runtime.extensions.register(
        point: mainContentContributions,
        id: ExtensionId('test.non-chat.pane'),
        value: MainContentContribution(
          order: 0,
          attach: (access) {
            if (access.session.strategyId != _strategy) return;
            access.open(
              MainContentPane(
                id: 'main',
                title: 'Non-Chat strategy',
                createPresentation: () => placeLocation
                    ? access.buildSessionAccessoryLocation(location)
                    : const Text('Plain strategy pane'),
              ),
            );
          },
        ),
      );
      addTearDown(pane.close);
    }

    Future<void> present(WidgetTester tester, Session session) async {
      current = session;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MainContentHost(
              extensions: fixture.runtime.extensions,
              session: session,
              isCurrent: () => identical(current, session),
            ),
          ),
        ),
      );
    }

    Future<void> until(
      WidgetTester tester,
      bool Function() ready,
      String reason,
    ) async {
      // Real AOT replies and widget-zone continuations both need to advance.
      final deadline = DateTime.now().add(_bound);
      while (!ready() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
      }
      expect(ready(), isTrue, reason: reason);
    }

    Future<void> waitForText(WidgetTester tester, String label) => until(
      tester,
      () => find.text(label).evaluate().isNotEmpty,
      'Waiting for "$label".',
    );

    Future<void> waitForObservation(
      WidgetTester tester,
      int before,
      String name,
    ) => until(
      tester,
      () =>
          fixture.recordReads > before &&
          find.widgetWithText(TextButton, 'Agent: $name').evaluate().isNotEmpty,
      'Waiting for an updated selector with $name selected.',
    );

    Future<StorageTransactionGate> selectAndHold(WidgetTester tester) async {
      await waitForText(tester, 'Agent: writer');
      final before = fixture.recordReads;
      await fixture.createAgent('reviewer');
      await waitForObservation(tester, before, 'writer');
      await tester.tap(find.text('Agent: writer'));
      await waitForText(tester, 'reviewer');
      final gate = fixture.probe.holdTransaction(afterCommit: true);
      addTearDown(gate.release);
      await tester.tap(find.text('reviewer'));
      await until(
        tester,
        () => gate.entered.isCompleted,
        'Waiting for the committed selection.',
      );
      return gate;
    }

    testWidgets(
      'a strategy without the location never reads or shows the selector',
      (tester) async {
        registerPane(placeLocation: false);
        await present(tester, graph.session);
        await tester.pumpAndSettle();
        expect(find.text('Plain strategy pane'), findsOneWidget);
        expect(find.textContaining('Agent'), findsNothing);
        expect(fixture.recordReads, 0);
        expect(fixture.probe.calls, isEmpty);
      },
    );

    testWidgets(
      'saved definitions update the mounted selector and persist only selection changes',
      (tester) => tester.runAsync(() async {
        registerPane();
        await present(tester, graph.session);
        final id = graph.session.id.value;
        Future<void> expectStored(String? agent, int revision) async {
          expect(_fields(await fixture.client.readSessionSelection(id)), (
            id,
            agent,
            revision,
          ));
        }

        Future<void> waitHidden() async {
          await until(
            tester,
            () =>
                fixture.recordReads > 0 &&
                find.text('Loading Agents...').evaluate().isEmpty &&
                find.textContaining('Agent:').evaluate().isEmpty,
            'confirmed empty selector',
          );
          expect(find.textContaining('Agent'), findsNothing);
          expect(find.byType(TextButton), findsNothing);
          expect(
            find.byWidgetPredicate((w) => w is SizedBox && w.width == 300),
            findsNothing,
          );
        }

        await waitHidden();
        await expectStored(null, 0);
        final writer = await fixture.createAgent('writer');
        await waitForText(tester, 'Agent: writer');
        await expectStored('writer', 1);
        expect(find.text('Refresh'), findsNothing);
        expect(find.text('Retry'), findsNothing);
        final renamed = await fixture.settings.updateRecord(writer, {
          'name': 'Writer',
          'instructions': 'Write.',
        });
        await waitForText(tester, 'Agent: Writer');
        final before = fixture.recordReads;
        final edited = await fixture.settings.updateRecord(renamed, {
          'name': 'Writer',
          'instructions': 'New instructions.',
        });
        await waitForObservation(tester, before, 'Writer');
        expect(find.text('Writer'), findsNothing);
        await expectStored('writer', 1);

        await tester.tap(find.text('Agent: Writer'));
        await waitForText(tester, 'Writer');
        final earlier = await fixture.createAgent('editor', name: 'Editor');
        await waitForText(tester, 'Editor');
        expect(
          tester.getTopLeft(find.text('Editor')).dy,
          lessThan(tester.getTopLeft(find.text('Writer')).dy),
        );
        final later = await fixture.settings.updateRecord(earlier, {
          'name': 'Zed',
          'instructions': 'Edit.',
        });
        await waitForText(tester, 'Zed');
        expect(
          tester.getTopLeft(find.text('Zed')).dy,
          greaterThan(tester.getTopLeft(find.text('Writer')).dy),
        );
        final other = await fixture.createAgent('author', name: 'Author');
        await waitForText(tester, 'Author');
        await fixture.settings.deleteRecord(later);
        await until(
          tester,
          () => find.text('Zed').evaluate().isEmpty,
          'unselected Agent removed',
        );
        expect(find.text('Author'), findsOneWidget);
        await expectStored('writer', 1);
        await fixture.settings.deleteRecord(edited);
        await waitForText(tester, 'Agent: Author');
        expect(find.text('Author'), findsOneWidget);
        await expectStored('author', 2);
        await fixture.settings.deleteRecord(other);
        await waitHidden();
        await expectStored(null, 3);
        await fixture.createAgent('again');
        await waitForText(tester, 'Agent: again');
        expect(find.text('again'), findsNothing);
        await expectStored('again', 4);
        _expectNoExecution(fixture.runtime, graph);
      }),
    );

    testWidgets(
      'a notification-triggered catalog failure reconciles storage and Retry observes repaired files',
      (tester) => tester.runAsync(() async {
        registerPane();
        final writer = await fixture.createAgent('writer');
        await present(tester, graph.session);
        await waitForText(tester, 'Agent: writer');
        final before = fixture.probe.calls.length;
        await fixture.settings.updateRecord(writer, {
          'name': 'Updated',
          'instructions': 'Write.',
        });
        // The save is acknowledged, but delivery awaits the next frame.
        final agents = Directory('${fixture.roots.configurationRoot}/agents');
        final saved = await agents.rename('${agents.path}-saved');
        final obstruction = await File(
          agents.path,
        ).writeAsString('private obstruction');
        await waitForText(tester, 'Agent catalog is unavailable.');
        expect(find.text('Agent: Unresolved Agent: writer'), findsOneWidget);
        expect(find.textContaining('private obstruction'), findsNothing);
        expect(find.textContaining(agents.path), findsNothing);
        expect(
          fixture.probe.calls
              .skip(before)
              .where((c) => c == projectStorageServiceQueryForSessionId),
          hasLength(2),
        );
        expect(fixture.recordReads, 2);
        await obstruction.delete();
        await saved.rename(agents.path);
        await tester.tap(find.text('Retry'));
        await waitForText(tester, 'Agent: Updated');
        expect(fixture.recordReads, 3);
        expect(find.text('Retry'), findsNothing);
        _expectNoExecution(fixture.runtime, graph);
      }),
    );

    testWidgets(
      'navigation fences queued work during automatic selection',
      (tester) => tester.runAsync(() async {
        registerPane();
        await present(tester, graph.session);
        await until(
          tester,
          () =>
              fixture.recordReads == 1 &&
              find.text('Loading Agents...').evaluate().isEmpty,
          'initial empty resolution',
        );
        final gate = fixture.probe.holdTransaction(afterCommit: true);
        addTearDown(gate.release);
        await fixture.createAgent('writer');
        await until(
          tester,
          () => gate.entered.isCompleted,
          'automatic selection committed',
        );
        await fixture.createAgent('editor');
        await tester.pump();
        await present(tester, graph.otherSession);
        await waitForText(tester, 'Loading Agents...');
        gate.release();
        await waitForText(tester, 'Agent: editor');
        expect(fixture.recordReads, 3);
        final a = graph.session.id.value;
        expect(_fields(await fixture.client.readSessionSelection(a)), (
          a,
          'writer',
          1,
        ));
        expect(find.text('Agent: writer'), findsNothing);
        _expectNoExecution(fixture.runtime, graph);
      }),
    );

    testWidgets(
      'a late update belongs to A after navigation to B',
      (tester) => tester.runAsync(() async {
        registerPane();
        final b = graph.otherSession.id.value;
        await fixture.createAgent('writer');
        await fixture.client.updateSessionSelection(b, 'writer', 0);
        await present(tester, graph.session);
        final gate = await selectAndHold(tester);
        await present(tester, graph.otherSession);
        // B's read can queue behind A's held acknowledgement, but not inherit it.
        await waitForText(tester, 'Loading Agents...');
        gate.release();
        await waitForText(tester, 'Agent: writer');
        expect(_fields(await fixture.client.readSessionSelection(b)), (
          b,
          'writer',
          1,
        ));
        expect(find.text('Agent: reviewer'), findsNothing);
        await present(tester, graph.session);
        await waitForText(tester, 'Agent: reviewer');
        _expectNoExecution(fixture.runtime, graph);
        expect(tester.takeException(), isNull);
      }),
    );

    for (final backendReplacement in [false, true]) {
      testWidgets(
        backendReplacement
            ? 'a mounted selector cannot refresh against a replacement backend'
            : 'retiring the selector during an update leaves its sibling interactive',
        (tester) => tester.runAsync(() async {
          registerPane();
          Session? invoked;
          final sibling = fixture.runtime.extensions.register(
            point: sessionAccessoryContributions,
            id: ExtensionId('test.independent.control'),
            value: SessionAccessoryContribution(
              location: location,
              order: 0,
              createPresentation: (access) => TextButton(
                onPressed: () => invoked = access.session,
                child: const Text('Sibling control'),
              ),
            ),
          );
          addTearDown(sibling.close);
          await fixture.createAgent('writer');
          await present(tester, graph.session);
          final gate = await selectAndHold(tester);
          await fixture.createAgent('pending');
          await tester.pump(); // Queue demand behind the unacknowledged write.
          final reads = fixture.recordReads;
          if (backendReplacement) {
            await fixture.replaceAgent();
          } else {
            await frontends.generations.single.close();
          }
          gate.release();
          await gate.settled.future.timeout(_bound);
          if (backendReplacement) {
            await waitForText(tester, 'Agent selection is unavailable.');
            await fixture.createAgent('another');
            await tester.pumpAndSettle();
            await tester.tap(find.text('Retry'));
            await tester.pumpAndSettle();
            expect(
              find.text('Agent selection is unavailable.'),
              findsOneWidget,
            );
            expect(fixture.recordReads, reads);
            expect(
              fixture.probe.calls,
              isEmpty,
              reason: 'The replacement was never called.',
            );
          } else {
            await tester.pumpAndSettle();
            expect(fixture.recordReads, reads);
            expect(find.text('Retry'), findsNothing);
            expect(find.textContaining('Agent:'), findsNothing);
          }
          await tester.tap(find.text('Sibling control'));
          expect(invoked, same(graph.session));
          final a = graph.session.id.value;
          expect(_fields(await fixture.client.readSessionSelection(a)), (
            a,
            'reviewer',
            2,
          ));
          expect(tester.takeException(), isNull);
        }),
      );
    }
  });
}

final class _Fixture {
  _Fixture(this.roots, {ProductIdSource? ids})
    : runtime = AdeleRuntime(ids: ids) {
    bootstrap = ApplicationPluginBootstrap(
      runtime.registry,
      runtime.extensions,
      createInfrastructureServices: _services,
      loadSettings: (catalog) async =>
          PreparedSettingsSnapshot.resolve(catalog),
      loadRecords: (catalog, installation) {
        _settings ??= GlobalSettingsService(
          catalog: catalog.settings,
          records: catalog.records,
          roots: roots,
        );
        return settings.loadStartupRecords(catalog, installation);
      },
      loadCurrentRecords: _loadCurrentRecords,
    );
  }

  final PlatformStorageRoots roots;
  final AdeleRuntime runtime;
  late final ApplicationPluginBootstrap bootstrap;
  late PluginBackendConnection agent;
  GlobalSettingsService? _settings;
  final _probes = <PluginBackendConnection, GatedProjectStorage>{};
  final _configurationHosts = <BackendConfigurationHost>[];
  int recordReads = 0;
  Future<void>? _closing;

  GlobalSettingsService get settings => _settings!;
  GatedProjectStorage get probe => _probes[agent]!;
  AgentCatalogServiceClient get catalog => AgentCatalogServiceClient(
    agent.channelFor(agent.defaultConfigurationContext, agentCatalogServiceId),
  );
  AgentSelectionServiceClient get client => AgentSelectionServiceClient(
    agent.channelFor(
      agent.defaultConfigurationContext,
      agentSelectionServiceId,
    ),
  );

  Future<StartupRecordsView> _loadCurrentRecords(
    PreparedPluginCatalog catalog,
    PreparedPluginInstallation installation,
  ) {
    recordReads++;
    return settings.loadCurrentRecords(catalog, installation);
  }

  Map<String, AdeleBackendDispatcher> _services(
    PluginBackendConnection connection,
  ) {
    final services = projectStorageServices(runtime.lifecycle, connection);
    final probe = GatedProjectStorage(services[projectStorageServiceId]!);
    _probes[connection] = probe;
    return {projectStorageServiceId: probe};
  }

  Future<RecordView> createAgent(
    String id, {
    String? name,
    String? instructions,
  }) => settings.createRecord(_type, ConfigurationRecordId(id), {
    'name': name ?? id,
    'instructions': instructions ?? '# $id\n\nReview the changes.',
  });

  Future<void> replaceAgent() async {
    final catalog = bootstrap.catalog!;
    final installation = catalog.installations.singleWhere(
      (entry) => entry.metadata.id.value == _plugin,
    );
    await agent.close();
    agent = await bootstrap.host!.startPlugin(
      pluginId: _plugin,
      artifactUri: installation.backendArtifactUri!,
      createInfrastructureServices: (connection) {
        final configuration = BackendConfigurationHost(
          connection: connection,
          catalog: catalog,
          installation: installation,
          loadRecords: _loadCurrentRecords,
        );
        _configurationHosts.add(configuration);
        return {
          ..._services(connection),
          backendConfigurationServiceId: configuration,
        };
      },
    );
    _expectSourceExposure(agent);
    final activation = await PluginBackendActivation.registerAdvertised(
      connection: agent,
      capabilities: runtime.registry,
      extensions: runtime.extensions,
      adapters: createRemoteExtensionAdapters(),
    );
    addTearDown(activation.close);
  }

  Future<Project> openProject(Directory source) =>
      runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: runtime.lifecycle.resolveProjectProvider(_projectProvider),
      );

  Future<SelectionGraph> createGraph(
    Directory source, {
    bool volatile = false,
  }) async => createSelectionSessions(
    runtime,
    volatile
        ? runtime.lifecycle.createProject(source.uri)
        : await openProject(source),
    _strategy,
  );

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    try {
      await bootstrap.close();
    } finally {
      try {
        await runtime.close();
      } finally {
        for (final probe in _probes.values) {
          await probe.close();
        }
        for (final configuration in _configurationHosts) {
          await configuration.close();
        }
        await _settings?.close();
      }
    }
  }
}

final class _NoHostServices implements InferenceContextSourceContext {
  _NoHostServices(this.session, this.runId);

  @override
  final Session session;
  @override
  final RunId runId;
  final requests = <Type>[];

  @override
  Future<T> requireHostService<T extends Object>() async {
    requests.add(T);
    throw UnsupportedError('Unexpected Agent inference service: $T');
  }
}

void _expectSourceExposure(PluginBackendConnection agent) {
  expect(agent.capabilityExposures, isEmpty);
  expect(agent.extensionExposures.single.toMap(), {
    'extensionPointId': inferenceContextSources.value,
    'extensionId': _instructionsSource,
    'serviceId': remoteRunBoundInferenceContextSourceServiceId,
    'configurationContext': 'default',
    'metadata': {'failureMode': 'required'},
  });
}

(String, String?, int) _fields(AgentSelectionSnapshot value) =>
    (value.sessionId, value.selectedAgentId, value.revision);

Matcher _failure(String code) => throwsA(
  isA<AgentSelectionFailure>()
      .having((failure) => failure.code, 'code', code)
      .having((failure) => failure.details, 'details', isEmpty),
);

void _expectNoExecution(AdeleRuntime runtime, SelectionGraph graph) {
  for (final original in [graph.session, graph.otherSession]) {
    final session = runtime.store.session(original.id)!;
    expect(session.strategyId, _strategy);
    expect(session.taskId, original.taskId);
    expect(runtime.store.runsForSession(session.id), isEmpty);
    expect(runtime.lifecycle.runActivitiesForSession(session.id), isEmpty);
    expect(
      () => runtime.lifecycle.resolveSessionStrategy(session.id),
      throwsA(isA<OrchestrationStrategyUnavailable>()),
    );
  }
  expect(runtime.registry.providersFor(environmentProviderCapability), isEmpty);
  expect(
    runtime.extensions.discover(orchestrationStrategyContributions),
    isEmpty,
  );
}

T _inspect<T>(Directory source, T Function(Database) inspect) {
  final database = sqlite3.open('${source.path}/.adele/data.db');
  try {
    return inspect(database);
  } finally {
    database.close();
  }
}

List<Map<String, Object?>> _rows(Database database, String sql) => [
  for (final row in database.select(sql)) Map<String, Object?>.from(row),
];

List<Map<String, Object?>> _selectionRows(Database database) =>
    _rows(database, 'SELECT * FROM adele_agent_selections ORDER BY session_id');

Map<String, Object?> _coreRows(Database database) => {
  for (final table in [
    'adele_product_projects',
    'adele_product_tasks',
    'adele_product_environments',
    'adele_product_sessions',
    'adele_product_session_environment_authority',
    'adele_product_runs',
  ])
    table: _rows(database, 'SELECT * FROM $table ORDER BY 1'),
};

final class _NoAllocationIds implements ProductIdSource {
  int calls = 0;
  Never _allocate() {
    calls++;
    throw StateError('Reopening selections must not allocate product IDs.');
  }

  @override
  ProjectId nextProjectId() => _allocate();
  @override
  TaskId nextTaskId() => _allocate();
  @override
  EnvironmentId nextEnvironmentId() => _allocate();
  @override
  SessionId nextSessionId() => _allocate();
}

Future<Directory> _temporary(String prefix) async {
  final directory = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() => directory.delete(recursive: true));
  return directory;
}
