@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/settings/record_collection_panel.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_run_model_preference.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../../app/test/support/model_preset_fixture.dart';
import '../../../../../../app/test/support/review_execution_fixture.dart';

part 'model_preset_run_cases.dart';

const _extensionId = '$modelConfigurationPluginId.run-model-preference';
const _peer = '$modelConfigurationPluginId.peer';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prepared = PreparedModelPreset(
    Directory.current.parent.parent.parent.parent,
  );
  late Directory installations;
  late File models;
  late File strategy;
  setUpAll(() async {
    await prepared.prepare();
    installations = Directory('${prepared.artifacts.path}/installations');
    final directory = Directory('${installations.path}/model-configuration');
    await prepared.installModel(directory, frontend: false);
    models = File('${prepared.artifacts.path}/models.aot');
    strategy = File('${prepared.artifacts.path}/strategy.aot');
    await prepared.compileBackend(
      'app/test/core/fixtures/remote_run_model_preference_probe.dart',
      models,
    );
    await prepared.compileBackend(
      'app/test/core/fixtures/remote_orchestration_probe.dart',
      strategy,
    );

    // A different owner can contribute the same shape to the same collection.
    final peer = await Directory('${installations.path}/peer').create();
    final schema = await File(
      '${directory.path}/records.schema.json',
    ).readAsString();
    await File(
      '${peer.path}/records.schema.json',
    ).writeAsString(schema.replaceAll(modelConfigurationPluginId, _peer));
    await File('${peer.path}/adele_plugin.installation.json').writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {'id': _peer, 'version': '1', 'displayName': 'Peer'},
        'recordsSchema': 'records.schema.json',
        'components': <String, Object?>{},
      }),
    );
  });

  late Directory temporary;
  late PlatformStorageRoots roots;
  setUp(() async {
    temporary = await temporaryDirectory('model-preset-settings-');
    roots = presetStorageRoots(temporary);
  });

  Future<ModelPresetFixture> start({bool gateStorage = false}) async {
    final f = ModelPresetFixture(roots);
    addTearDown(f.close);
    await f.start(installations, prepared, gateStorage: gateStorage);
    expect(f.bootstrap.state, ApplicationPluginState.ready);
    expect(f.bootstrap.catalog!.issues, isEmpty);
    final backend = f.bootstrap.backends.single;
    expect(
      backend.state,
      InstalledBackendState.active,
      reason: '${backend.failure}',
    );
    expect(backend.installation.frontend, isNull);
    expect(backend.installation.backendConsumedRecordTypes, [presetRecordType]);
    expect(backend.installation.backendConsumedCredentialSlots, isEmpty);
    expect(backend.installation.backendConsumedCapabilities, isEmpty);
    expect(backend.installation.backendRecordApplyHandlers, isEmpty);
    expect(backend.installation.runModelPreferenceSource?.value, _extensionId);
    expect(f.connection.capabilityExposures, isEmpty);
    expect(f.connection.extensionExposures.single.toMap(), {
      'extensionPointId': runModelPreferencesExtensionPoint.value,
      'extensionId': _extensionId,
      'serviceId': remoteRunModelPreferenceServiceId,
      'configurationContext': 'default',
      'metadata': <String, Object?>{},
    });
    expect(f.reads, 0);
    return f;
  }

  test(
    'live Settings edits preserve durable Session identity without provider execution',
    () async {
      final f = await start();
      final source = await temporaryDirectory('model-preset-project-');
      final graph = await f.sessions(source);
      final session = graph.session.id.value;
      final other = graph.otherSession.id.value;
      final catalog = f.catalog;
      final selections = f.selections;
      final empty = await catalog.readPresets();
      expect(empty.isComplete, isTrue);
      expect(empty.presets, isEmpty);
      expect(
        await Directory('${roots.configurationRoot}/model-presets').exists(),
        isFalse,
      );
      expect(selectionTuple(await selections.readSessionSelection(session)), (
        session,
        null,
        0,
      ));
      expect(selectionTuple(await selections.readSessionSelection(other)), (
        other,
        null,
        0,
      ));
      expect(f.rows(graph.project), isEmpty);
      expect(
        f.reads,
        1,
        reason: 'Reading Session state does not observe Settings.',
      );

      final peer = await f.settings.createRecord(
        RecordTypeId('$_peer.preset'),
        ConfigurationRecordId('private'),
        {...presetValues, 'description': 'Peer only'},
      );
      // Distinct initial files can carry the same label, even across owners.
      final zulu = await f.create('zulu', {
        ...presetValues,
        'name': 'Second preset',
      });
      await f.settings.updateRecord(zulu, presetValues);
      final first = await f.create('alpha', {
        ...presetValues,
        'name': 'First preset',
      });
      final alpha = await f.settings.updateRecord(first, {
        ...presetValues,
        'reasoning-effort': 'none',
      });
      final before = await catalog.readPresets();
      expect(before.isComplete, isTrue);
      expect(
        before.presets.map(
          (p) => (
            p.presetId,
            p.name,
            p.model.providerId,
            p.model.modelId,
            p.reasoningEffort,
          ),
        ),
        [
          (
            'alpha',
            presetValues['name'],
            offlineModel['provider-id'],
            offlineModel['model-id'],
            'none',
          ),
          (
            'zulu',
            presetValues['name'],
            offlineModel['provider-id'],
            offlineModel['model-id'],
            null,
          ),
        ],
      );
      await expectLater(
        selections.updateSessionSelection(session, peer.id.value, 0),
        _failure('preset_not_found'),
      );
      expect(
        selectionTuple(
          await selections.updateSessionSelection(session, 'alpha', 0),
        ),
        (session, 'alpha', 1),
      );
      expect(selectionTuple(await selections.readSessionSelection(other)), (
        other,
        null,
        0,
      ));

      // Keep the original edit baseline across catalog and selection reads.
      final edited = await f.settings.updateRecord(alpha, {
        ...presetValues,
        'name': 'Renamed',
        'model': {...offlineModel, 'model-id': 'Other:2'},
      });
      final updated = (await catalog.readPresets()).presets.first;
      expect(
        (updated.presetId, updated.name, updated.model.modelId),
        ('alpha', 'Renamed', 'Other:2'),
      );
      expect(selectionTuple(await selections.readSessionSelection(session)), (
        session,
        'alpha',
        1,
      ));
      await f.settings.deleteRecord(edited);
      final deleted = await catalog.readPresets();
      expect(deleted.isComplete, isTrue);
      expect(deleted.presets.single.presetId, 'zulu');
      expect(selectionTuple(await selections.readSessionSelection(session)), (
        session,
        'alpha',
        1,
      ));
      expect(f.rows(graph.project), [
        {'session_id': session, 'selected_preset_id': 'alpha', 'revision': 1},
      ]);
      expect(
        selectionTuple(
          await selections.updateSessionSelection(session, 'zulu', 1),
        ),
        (session, 'zulu', 2),
      );
      expectNoInference(f, graph);
      await f.close();
      final reopened = await start();
      await expectLater(
        reopened.selections.readSessionSelection(session),
        _failure('storage_unavailable'),
      );
      expect((await reopened.open(source)).id, graph.project.id);
      expect(
        selectionTuple(await reopened.selections.readSessionSelection(session)),
        (session, 'zulu', 2),
      );
      expect(
        selectionTuple(await reopened.selections.readSessionSelection(other)),
        (other, null, 0),
      );
      expectNoInference(reopened, graph);
    },
  );

  test(
    'resolution persists independent choices and lazily reconciles deletion after reopen',
    () async {
      final f = await start();
      final source = await temporaryDirectory('model-preset-resolution-');
      final graph = await f.sessions(source);
      final session = graph.session.id.value;
      final other = graph.otherSession.id.value;
      final client = f.selections;
      final empty = await client.resolveSessionSelection(session);
      expect(empty.isComplete, isTrue);
      expect(empty.choices, isEmpty);
      expect(selectionTuple(empty.selection), (session, null, 0));
      expect(f.rows(graph.project), isEmpty);

      await f.create('a', {...presetValues, 'name': 'Work'});
      final personal = await f.create('z', {
        ...presetValues,
        'name': 'Personal',
        'description': 'private',
        'reasoning-effort': 'none',
      });
      final initial = await client.resolveSessionSelection(session);
      expect(selectionTuple(initial.selection), (session, 'z', 1));
      expect(initial.choices.map((c) => c.presetId), ['z', 'a']);
      expect(initial.choices.map((c) => c.reasoningEffort), ['none', null]);
      expect(f.reads, 2, reason: 'One configuration read per resolution.');
      expect(f.rows(graph.project), [
        {'session_id': session, 'selected_preset_id': 'z', 'revision': 1},
      ]);
      await f.settings.updateRecord(personal, {
        'name': 'Zed',
        'model': {
          'provider-id': 'dev.offline.renamed',
          'model-id': ' Org/Mixed@v2 ',
        },
        'reasoning-effort': 'high',
      });
      final sibling = await client.resolveSessionSelection(other);
      expect(selectionTuple(sibling.selection), (other, 'a', 1));
      expectNoInference(f, graph);
      await f.close();

      final reopened = await start();
      await reopened.open(source);
      final fresh = reopened.selections;
      final preserved = await fresh.resolveSessionSelection(session);
      expect(selectionTuple(preserved.selection), (session, 'z', 1));
      final choice = preserved.choices.last;
      expect(
        (
          choice.presetId,
          choice.name,
          choice.model.providerId,
          choice.model.modelId,
          choice.reasoningEffort,
        ),
        ('z', 'Zed', 'dev.offline.renamed', ' Org/Mixed@v2 ', 'high'),
      );
      final records = (await reopened.settings.loadRecords(
        RecordCollectionId('model-presets'),
      )).records;
      await reopened.settings.deleteRecord(
        records.singleWhere((r) => r.id.value == 'z'),
      );
      expect(selectionTuple(await fresh.readSessionSelection(session)), (
        session,
        'z',
        1,
      ));
      final replaced = await fresh.resolveSessionSelection(session);
      expect(selectionTuple(replaced.selection), (session, 'a', 2));
      await reopened.settings.deleteRecord(
        records.singleWhere((r) => r.id.value == 'a'),
      );
      final cleared = await fresh.resolveSessionSelection(session);
      expect(selectionTuple(cleared.selection), (session, null, 3));
      expect(
        selectionTuple(
          (await fresh.resolveSessionSelection(session)).selection,
        ),
        (session, null, 3),
      );
      expect(selectionTuple(await fresh.readSessionSelection(other)), (
        other,
        'a',
        1,
      ));
      await reopened.create('new');
      final restored = await fresh.resolveSessionSelection(session);
      expect(selectionTuple(restored.selection), (session, 'new', 4));
      expectNoInference(reopened, graph);
    },
  );

  test(
    'partial observations allow positive evidence; clearing needs no observation',
    () async {
      final f = await start();
      final graph = await f.sessions(temporary, volatile: true);
      final id = graph.session.id.value;
      final record = await f.create('visible');
      final directory = Directory('${roots.configurationRoot}/model-presets');
      await File(
        '${directory.path}/broken.toml',
      ).writeAsString('invalid = [ # private data');
      final partial = await f.catalog.readPresets();
      expect(partial.isComplete, isFalse);
      expect(partial.presets.single.presetId, 'visible');
      final unselected = await f.selections.resolveSessionSelection(id);
      expect(unselected.isComplete, isFalse);
      expect(selectionTuple(unselected.selection), (id, null, 0));
      expect(f.rows(graph.project), isEmpty);
      await expectLater(
        f.selections.updateSessionSelection(id, 'missing', 0),
        _failure('catalog_incomplete'),
      );
      expect(
        selectionTuple(
          await f.selections.updateSessionSelection(id, 'visible', 0),
        ),
        (id, 'visible', 1),
      );
      final present = await f.selections.resolveSessionSelection(id);
      expect(present.isComplete, isFalse);
      expect(present.choices.single.presetId, 'visible');
      expect(selectionTuple(present.selection), (id, 'visible', 1));
      await f.settings.deleteRecord(record);
      final omitted = await f.selections.resolveSessionSelection(id);
      expect(omitted.isComplete, isFalse);
      expect(omitted.choices, isEmpty);
      expect(selectionTuple(omitted.selection), (id, 'visible', 1));
      final allInvalid = await f.catalog.readPresets();
      expect(allInvalid.presets, isEmpty);
      expect(allInvalid.isComplete, isFalse);
      await f.create('visible', {...presetValues, 'name': 'Recreated'});
      expect((await f.catalog.readPresets()).presets.single.name, 'Recreated');
      expect(selectionTuple(await f.selections.readSessionSelection(id)), (
        id,
        'visible',
        1,
      ));
      await directory.rename('${directory.path}-saved');
      await File(directory.path).writeAsString('private obstruction');
      await expectLater(
        f.catalog.readPresets(),
        throwsA(
          isA<ModelPresetCatalogFailure>()
              .having((e) => e.code, 'code', 'unavailable')
              .having(
                (e) => e.message,
                'message',
                isNot(contains(directory.path)),
              )
              .having((e) => e.details, 'details', isEmpty),
        ),
      );
      await expectLater(
        f.selections.updateSessionSelection(id, 'visible', 1),
        _failure('catalog_unavailable'),
      );
      await expectLater(
        f.selections.resolveSessionSelection(id),
        _failure('catalog_unavailable'),
      );
      final reads = f.reads;
      expect(
        selectionTuple(await f.selections.updateSessionSelection(id, null, 1)),
        (id, null, 2),
      );
      expect(selectionTuple(await f.selections.readSessionSelection(id)), (
        id,
        null,
        2,
      ));
      expect(f.reads, reads);
    },
  );

  test(
    'selection and Run dispatchers share one initial write but observe separately',
    () async {
      final f = await start(gateStorage: true);
      final graph = await f.sessions(temporary, volatile: true);
      final id = graph.session.id.value;
      final capture = RemoteRunModelPreferenceServiceClient(
        f.connection.channelFor(
          f.connection.defaultConfigurationContext,
          remoteRunModelPreferenceServiceId,
        ),
      );
      final first = await f.create('personal', {
        ...presetValues,
        'name': 'Personal',
      });
      await f.create('work', {..._firstValues, 'name': 'Work'});
      final gate = f.storage.holdTransaction();
      addTearDown(gate.release);
      final resolution = f.selections.resolveSessionSelection(id);
      await gate.entered.future.timeout(presetWaitBound);
      final run = capture.captureRun(id, 'initial-run');
      // Change the definition and order while the selector's INSERT is held.
      // Round-trip on a third dispatcher before letting the first write finish.
      await f.settings.updateRecord(first, {
        'name': 'Zed',
        'model': {...offlineModel, 'model-id': ' Edited/Personal '},
        'reasoning-effort': 'none',
      });
      await f.catalog.readPresets().timeout(presetWaitBound);
      expect(f.storage.calls, [
        projectStorageServiceEnsureSchemaForSessionId,
        projectStorageServiceQueryForSessionId,
        projectStorageServiceTransactionForSessionId,
      ]);
      gate.release();
      final observed = await resolution.timeout(presetWaitBound);
      expect(selectionTuple(observed.selection), (id, 'personal', 1));
      final choice = observed.choices.first;
      expect(
        (
          choice.presetId,
          choice.model.providerId,
          choice.model.modelId,
          choice.reasoningEffort,
        ),
        (
          'personal',
          offlineModel['provider-id'],
          offlineModel['model-id'],
          null,
        ),
      );
      final preference = (await run.timeout(presetWaitBound))!;
      expect(
        (preference.providerId, preference.modelId, preference.reasoningEffort),
        (offlineModel['provider-id'], ' Edited/Personal ', 'none'),
      );
      expect(
        f.storage.calls.where(
          (call) => call == projectStorageServiceTransactionForSessionId,
        ),
        hasLength(1),
      );
      expect(
        f.storage.calls.where(
          (call) => call == projectStorageServiceQueryForSessionId,
        ),
        hasLength(2),
      );
      expect(
        f.reads,
        3,
        reason: 'Both resolutions plus the catalog round-trip.',
      );
      expect(f.rows(graph.project), [
        {'session_id': id, 'selected_preset_id': 'personal', 'revision': 1},
      ]);
      expectNoInference(f, graph);
    },
  );

  for (final revision in [0, 1]) {
    test(
      'automatic write at revision $revision cannot overwrite a competing commit',
      () async {
        final f = await start(gateStorage: true);
        final graph = await f.sessions(temporary, volatile: true);
        final id = graph.session.id.value;
        await f.create('auto', {...presetValues, 'name': 'Auto'});
        await f.create('winner');
        if (revision == 1) {
          await f.selections.updateSessionSelection(id, null, 0);
        }
        final before = f.storage.calls.length;
        final gate = f.storage.holdTransaction();
        addTearDown(gate.release);
        final failed = expectLater(
          f.selections.resolveSessionSelection(id),
          _failure('outcome_uncertain'),
        );
        await gate.entered.future.timeout(presetWaitBound);
        // A separate writer wins after the backend's authoritative read.
        await ProjectStorageHost(
          lifecycle: f.runtime.lifecycle,
          owner: PluginId(modelConfigurationPluginId),
          validateAccess: f.connection.validateInfrastructureContext,
        ).transactionForSession(id, [
          RelationalStatement(
            sql: revision == 0
                ? 'INSERT INTO adele_model_preset_selections (session_id, selected_preset_id, revision) VALUES (:session, :preset, :next)'
                : 'UPDATE adele_model_preset_selections SET selected_preset_id = :preset, revision = :next WHERE session_id = :session',
            parameters: {
              ':session': id,
              ':preset': 'winner',
              ':next': revision + 1,
            },
            expectedRows: 1,
          ),
        ], ProjectStorageAccessMode.durableOrTemporary);
        gate.release();
        await gate.settled.future.timeout(presetWaitBound);
        await failed.timeout(presetWaitBound);
        expect(
          f.storage.calls
              .skip(before)
              .where((c) => c == projectStorageServiceTransactionForSessionId),
          hasLength(1),
        );
        expect(f.rows(graph.project), [
          {
            'session_id': id,
            'selected_preset_id': 'winner',
            'revision': revision + 1,
          },
        ]);
        expect(selectionTuple(await f.selections.readSessionSelection(id)), (
          id,
          'winner',
          revision + 1,
        ));
        expect(f.reads, 1);
        expectNoInference(f, graph);
      },
    );
  }

  for (final automatic in [false, true]) {
    test(
      'retirement fences an admitted ${automatic ? 'resolution' : 'update'} and both retained clients',
      () async {
        final f = await start(gateStorage: true);
        final graph = await f.sessions(temporary, volatile: true);
        final id = graph.session.id.value;
        final other = await f.sessions(
          await temporaryDirectory('model-preset-other-'),
          volatile: true,
        );
        await f.create('known');
        final catalog = f.catalog;
        final selections = f.selections;
        final gate = f.storage.holdTransaction(afterCommit: true);
        addTearDown(gate.release);
        final pending = expectLater(
          automatic
              ? selections.resolveSessionSelection(id)
              : selections.updateSessionSelection(id, 'known', 0),
          _failure('outcome_uncertain'),
        );
        final bound = const Duration(seconds: 10);
        await gate.entered.future.timeout(bound);
        expect(f.rows(graph.project), [
          {'session_id': id, 'selected_preset_id': 'known', 'revision': 1},
        ]);
        f.connection.revokeInfrastructureContext();
        await pending.timeout(bound);
        gate.release();
        await gate.settled.future.timeout(bound);
        expect(
          f.storage.calls.where(
            (c) => c == projectStorageServiceTransactionForSessionId,
          ),
          hasLength(1),
        );
        await f.bootstrap.close();
        await expectLater(
          selections.readSessionSelection(id),
          throwsA(isA<PluginConnectionClosed>()),
        );
        await expectLater(
          catalog.readPresets(),
          throwsA(isA<PluginConnectionClosed>()),
        );
        await f.start(installations, prepared, gateStorage: true);
        expect(selectionTuple(await f.selections.readSessionSelection(id)), (
          id,
          'known',
          1,
        ));
        expect(
          selectionTuple(
            await f.selections.readSessionSelection(other.session.id.value),
          ),
          (other.session.id.value, null, 0),
        );
        expect(f.rows(other.project), isEmpty);
        final path = File(
          f.runtime.lifecycle.existingDatabaseForProject(graph.project)!.path,
        );
        expect(await path.exists(), isTrue);
        expectNoInference(f, graph);
        await f.close();
        expect(await path.exists(), isFalse);
        final fresh = await start();
        final recreated = await fresh.sessions(temporary, volatile: true);
        expect(recreated.session.id, graph.session.id);
        expect(
          selectionTuple(await fresh.selections.readSessionSelection(id)),
          (id, null, 0),
        );
      },
    );
  }

  testWidgets(
    'a Session automatically selects and reconciles Settings presets without a provider',
    (tester) => tester.runAsync(() async {
      final root = await temporaryDirectory('generated-preset-selector-');
      await prepared.installModel(
        Directory('${root.path}/model-configuration'),
        frontend: true,
      );
      final (f, graph) = await prepared.startSelectors(root, temporary);
      expectNoInference(f, graph);
      final collection = RecordCollectionId('model-presets');
      final frontends = await startPresetFrontends(f);
      await _showPresetSettings(tester, f, frontends);
      final add = _key('records-add-$collection');
      await pumpUntil(
        tester,
        () => tester.widget<FilledButton>(add).onPressed != null,
        'empty Model Presets collection',
      );
      await _press(tester, add);
      const name = 'Fast';
      final values = {...presetValues, 'name': name};
      expect(_key('record-presence-$collection-model'), findsNothing);
      final effort = _key('record-input-$collection-reasoning-effort');
      await pumpUntil(
        tester,
        () => effort.evaluate().isNotEmpty,
        'prepared preset form',
      );
      DropdownButton<String> menu() =>
          tester.widget<DropdownButton<String>>(effort);
      expect(
        _key('record-presence-$collection-reasoning-effort'),
        findsNothing,
      );
      expect(menu().value, isNull);
      expect(menu().onChanged, isNull, reason: 'No target model yet.');
      expect(menu().items!.map((item) => item.value), [null]);
      await _enter(tester, _key('record-input-$collection-name'), name);
      await _authorReference(
        tester,
        offlineModel['provider-id']!,
        offlineModel['model-id']!,
      );
      expect(menu().onChanged, isNotNull);
      expect(menu().items!.map((item) => item.value), [
        null,
        'none',
        'minimal',
        'low',
        'medium',
        'high',
        'xhigh',
        'max',
      ]);
      expect(
        find.textContaining('Explicit choices are unverified'),
        findsOneWidget,
      );
      // Explicit None and absence must both be selectable through this one
      // generic control, even with no provider and a manually entered model.
      await _press(tester, effort);
      await tester.pump(const Duration(milliseconds: 300));
      await _press(tester, find.text('None').last);
      await tester.pump(const Duration(milliseconds: 300));
      expect(menu().value, 'none');
      await _press(tester, effort);
      await tester.pump(const Duration(milliseconds: 300));
      await _press(tester, find.text('Provider default').last);
      await tester.pump(const Duration(milliseconds: 300));
      expect(menu().value, isNull);
      await _press(tester, _key('record-create-$collection'));
      await pumpUntil(
        tester,
        () => find.widgetWithText(ExpansionTile, name).evaluate().isNotEmpty,
        'acknowledged preset row',
      );
      final saved = (await f.settings.loadRecords(collection)).records.single;
      expect(saved.values, values);
      expect(saved.id.value, isNot('fast'));
      final file = File('${f.settings.collectionPath(collection)}/fast.toml');
      final contents = await file.readAsString();
      expect(contents, contains('recordId = "${saved.id.value}"'));
      expect(contents, contains('name = "$name"'));
      final catalog = await f.catalog.readPresets();
      expect(catalog.isComplete, isTrue);
      final preset = catalog.presets.single;
      expect(
        (
          preset.presetId,
          preset.name,
          preset.model.providerId,
          preset.model.modelId,
          preset.reasoningEffort,
        ),
        (
          saved.id.value,
          name,
          offlineModel['provider-id'],
          offlineModel['model-id'],
          null,
        ),
      );

      final session = graph.session.id.value;
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        null,
        0,
      ));
      await SelectorPane(f).present(tester, graph.session);
      await waitForText(tester, 'Model Preset: $name');
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        saved.id.value,
        1,
      ));
      const renamed = 'Renamed offline preset';
      final updated = await f.settings.updateRecord(saved, {
        ...saved.values,
        'name': renamed,
      });
      final earlier = await f.create('early', {
        ...presetValues,
        'name': 'Earlier',
      });
      await tapText(tester, 'Refresh');
      await waitForText(tester, 'Model Preset: $renamed');
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        saved.id.value,
        1,
      ));
      expect(
        await file.readAsString(),
        contents.replaceFirst('name = "$name"', 'name = "$renamed"'),
      );
      await f.settings.deleteRecord(updated);
      await tapText(tester, 'Refresh');
      await waitForText(tester, 'Model Preset: Earlier');
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        'early',
        2,
      ));
      await f.settings.deleteRecord(earlier);
      await tapText(tester, 'Refresh');
      await waitForText(tester, noModelPreset);
      expect(find.widgetWithText(TextButton, noModelPreset), findsNothing);
      expect(find.textContaining('Configured provider:'), findsNothing);
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        null,
        3,
      ));
      await f.create('new');
      await tapText(tester, 'Refresh');
      await waitForText(tester, 'Model Preset: Same name');
      expect(selectionTuple(await f.selections.readSessionSelection(session)), (
        session,
        'new',
        4,
      ));
      expectNoInference(f, graph);
      expect(tester.takeException(), isNull);
    }),
  );

  _registerRunCases(({
    stock = _StockArtifact.healthy,
    restore,
    selector = false,
  }) async {
    final root = await temporaryDirectory('model-preset-run-installations-');
    await _prepareRunInstallations(
      root,
      prepared,
      stock,
      selector: selector,
      models: models,
      strategy: strategy,
    );
    final f = ModelPresetFixture(roots);
    addTearDown(f.close);
    // Establish the canonical graph before installing the executable strategy.
    final Session session;
    if (restore == null) {
      session = (await f.sessions(temporary)).session;
    } else {
      await f.open(temporary);
      session = f.runtime.store.session(restore)!;
    }
    await f.start(root, prepared, startupArguments: _runArguments);
    return _StockRuns(f, session);
  });
}

Future<void> _showPresetSettings(
  WidgetTester tester,
  ModelPresetFixture fixture,
  ApplicationFrontendBootstrap frontends,
) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: RecordCollectionPanel(
        service: fixture.settings,
        collection: RecordCollectionId('model-presets'),
        frontends: frontends,
      ),
    ),
  ),
);

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _authorReference(
  WidgetTester tester,
  String provider,
  String model,
) async {
  Future<void> press(String text) async {
    await waitForText(tester, text);
    await _press(tester, find.text(text));
    await tester.pump(const Duration(milliseconds: 300));
  }

  await press('Browse models...');
  await press('Enter manually');
  await press('Enter provider ID instead');
  final inputs = find.descendant(
    of: find.byType(Dialog),
    matching: find.byType(TextField),
  );
  expect(inputs, findsNWidgets(2));
  await _enter(tester, inputs.first, provider);
  await _enter(tester, inputs.last, model);
  await press('Use reference');
}

Future<void> _press(WidgetTester tester, Finder control) async {
  await tester.ensureVisible(control);
  await tester.pump();
  await tester.tap(control);
  await tester.pump();
}

Future<void> _enter(WidgetTester tester, Finder control, String value) async {
  await tester.ensureVisible(control);
  await tester.enterText(control, value);
  await tester.pump();
}

Matcher _failure(String code) => throwsA(
  isA<ModelPresetSelectionFailure>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.details, 'details', isEmpty),
);
