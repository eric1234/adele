@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/backend_configuration_host.dart';
import 'package:adele_desktop/core/remote_inference_context_host.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_plugin_backend_support/adele_backend_configuration.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:model_configuration_contract/model_configuration_contract.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/agent_selector_installation.dart';
import '../../test/support/model_preset_fixture.dart';
import '../../test/support/selection_sessions.dart';

const _defaultAgent = 'Agent: Editor';
const _defaultPreset = 'Model Preset: Edit model';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prepared = PreparedModelPreset(Directory.current.parent);
  group('compiled Agent and Model Preset selectors', () {
    late Directory root;
    late ModelPresetFixture f;
    late SelectionGraph graph;
    late ApplicationFrontendBootstrap frontends;
    setUpAll(() async {
      await prepared.prepare();
      root = await temporaryDirectory('mixed-selector-installations-');
      await prepared.installModel(
        Directory('${root.path}/model-configuration'),
        frontend: true,
      );
      final agent = Directory('${root.path}/agent-configuration');
      await prepared.compileBackend(
        'plugins/agent_configuration/packages/backend/bin/agent_configuration_backend.dart',
        File('${agent.path}/backend.aot'),
      );
      await publishAgentSelector(
        agent,
        repositoryRoot: prepared.repositoryRoot,
      );
    });
    setUp(() async {
      final source = await temporaryDirectory('model-preset-settings-');
      (f, graph) = await prepared.startSelectors(root, source);
      expect(f.bootstrap.catalog!.issues, isEmpty);
      for (final backend in f.bootstrap.backends) {
        expect(
          backend.state,
          InstalledBackendState.active,
          reason: '${backend.failure}',
        );
      }
      frontends = await startPresetFrontends(f);
      expect(
        f.runtime.extensions
            .discover(sessionAccessoryContributions)
            .map((b) => b.id.value),
        unorderedEquals([
          '$agentConfigurationPluginId.selector',
          '$modelConfigurationPluginId.selector',
        ]),
      );
    });

    Future<void> createRecords() async {
      await f.settings.createRecord(
        RecordTypeId('$agentConfigurationPluginId.agent'),
        ConfigurationRecordId('review'),
        {'name': 'Reviewer', 'instructions': 'Review the request.'},
      );
      await f.settings.createRecord(
        RecordTypeId('$agentConfigurationPluginId.agent'),
        ConfigurationRecordId('edit'),
        {'name': 'Editor', 'instructions': 'Edit the request.'},
      );
      await f.create('review', {...presetValues, 'name': 'Review model'});
      await f.create('edit', {...presetValues, 'name': 'Edit model'});
    }

    testWidgets(
      'a strategy omitting the location shows and queries neither selector',
      (tester) => tester.runAsync(() async {
        await createRecords();
        final pane = SelectorPane(f, placeLocation: false);
        await pane.present(tester, graph.session);
        await tester.pumpAndSettle();
        expect(find.text('Plain strategy pane'), findsOneWidget);
        expect(find.textContaining('Agent'), findsNothing);
        expect(find.textContaining('Model Preset'), findsNothing);
        expect(f.reads, 0);
        expect(f.storage.calls, isEmpty);
        expectNoInference(f, graph);
      }),
    );

    testWidgets(
      'only Agent saves update live, including the first Agent beside a usable Model Preset',
      (tester) => tester.runAsync(() async {
        await f.create('edit', {...presetValues, 'name': 'Edit model'});
        final review = await f.create('review', {
          ...presetValues,
          'name': 'Review model',
        });
        final pane = SelectorPane(f);
        await pane.present(tester, graph.session);
        await waitForText(tester, _defaultPreset);
        await pumpUntil(
          tester,
          () =>
              f.reads == 2 && find.text('Loading Agents...').evaluate().isEmpty,
          'both initial observations',
        );
        expect(find.textContaining('Agent'), findsNothing);
        expect(find.text('Refresh'), findsOneWidget);
        await chooseSelector(
          tester,
          _defaultPreset,
          'Review model',
          'Model Preset: Review model',
        );
        final before = f.reads;
        await f.settings.updateRecord(review, {
          ...presetValues,
          'name': 'Revised model',
        });
        await tester.pumpAndSettle();
        expect(find.text('Model Preset: Review model'), findsOneWidget);
        await tapText(tester, 'Refresh');
        await waitForText(tester, 'Model Preset: Revised model');
        expect(
          f.reads,
          before + 1,
          reason: 'Only the explicit Model Preset refresh reads definitions.',
        );

        final editor = await f.settings.createRecord(
          RecordTypeId('$agentConfigurationPluginId.agent'),
          ConfigurationRecordId('edit'),
          {'name': 'Editor', 'instructions': 'Edit.'},
        );
        await waitForText(tester, _defaultAgent);
        expect(
          tester
              .widgetList<Text>(
                find.textContaining(RegExp('^(Agent|Model Preset):')),
              )
              .map((w) => w.data),
          [_defaultAgent, 'Model Preset: Revised model'],
        );
        expect(find.text('Refresh'), findsOneWidget);
        await tapText(tester, 'Model Preset: Revised model');
        await waitForText(tester, 'Edit model');
        final expanded = f.reads;
        await f.settings.updateRecord(editor, {
          'name': 'Copy editor',
          'instructions': 'Revise.',
        });
        await waitForText(tester, 'Agent: Copy editor');
        expect(f.reads, expanded + 1);
        expect(find.text('Edit model'), findsOneWidget);
        await tapText(tester, 'Edit model');
        await waitForText(tester, _defaultPreset);
        expect(find.text('Agent: Copy editor'), findsOneWidget);
        expectNoInference(f, graph);
      }),
    );

    testWidgets(
      'navigation fences a pending Model acknowledgement and restores each Session independently',
      (tester) => tester.runAsync(() async {
        await createRecords();
        final pane = SelectorPane(f);
        await pane.present(tester, graph.session);
        await waitForText(tester, _defaultAgent);
        await waitForText(tester, _defaultPreset);
        expectNoInference(f, graph);
        expect(
          tester
              .widgetList<Text>(
                find.textContaining(RegExp('^(Agent|Model Preset):')),
              )
              .map((w) => w.data),
          [_defaultAgent, _defaultPreset],
          reason: 'Both contributions are mounted in declared order.',
        );
        await chooseSelector(
          tester,
          _defaultAgent,
          'Reviewer',
          'Agent: Reviewer',
        );
        await tapText(tester, _defaultPreset);
        await waitForText(tester, 'Review model');
        final gate = f.storage.holdTransaction(afterCommit: true);
        addTearDown(gate.release);
        await tapText(tester, 'Review model');
        await pumpUntil(
          tester,
          () => gate.entered.isCompleted,
          'committed Model selection',
        );
        await pane.present(tester, graph.otherSession);
        await waitForText(tester, 'Loading Model Presets...');
        gate.release();
        await waitForText(tester, _defaultAgent);
        await waitForText(tester, _defaultPreset);
        expect(find.text('Agent: Reviewer'), findsNothing);
        expect(find.text('Model Preset: Review model'), findsNothing);
        expect(
          selectionTuple(
            await f.selections.readSessionSelection(
              graph.otherSession.id.value,
            ),
          ),
          (graph.otherSession.id.value, 'edit', 1),
        );
        await pane.present(tester, graph.session);
        await waitForText(tester, 'Agent: Reviewer');
        await waitForText(tester, 'Model Preset: Review model');
        expect(
          selectionTuple(
            await f.selections.readSessionSelection(graph.session.id.value),
          ),
          (graph.session.id.value, 'review', 2),
        );
        expectNoInference(f, graph);
        expect(tester.takeException(), isNull);
      }),
    );

    for (final unavailable in [
      modelConfigurationPluginId,
      agentConfigurationPluginId,
    ]) {
      testWidgets(
        'failure then retirement of $unavailable leaves the other control usable',
        (tester) => tester.runAsync(() async {
          await createRecords();
          final modelFailed = unavailable == modelConfigurationPluginId;
          final backend = f.bootstrap.backends.singleWhere(
            (b) => b.installation.metadata.id.value == unavailable,
          );
          final generation = frontends.generations.singleWhere(
            (g) => identical(g.installation, backend.installation),
          );
          final connection = backend.connection!;
          await connection.close();
          await connection.terminated.timeout(presetWaitBound);
          final pane = SelectorPane(f);
          await pane.present(tester, graph.session);
          final failure = modelFailed
              ? 'Model Preset selection is unavailable.'
              : 'Agent selection is unavailable.';
          await waitForText(tester, failure);
          final idle = modelFailed ? _defaultAgent : _defaultPreset;
          final choice = modelFailed ? 'Reviewer' : 'Review model';
          final selected = modelFailed
              ? 'Agent: Reviewer'
              : 'Model Preset: Review model';
          await chooseSelector(tester, idle, choice, selected);
          expect(find.text(failure), findsOneWidget);
          await generation.close();
          await pumpUntil(
            tester,
            () => find.text(failure).evaluate().isEmpty,
            'retired selector removal',
          );
          expect(find.text(selected), findsOneWidget);
          await chooseSelector(
            tester,
            selected,
            modelFailed ? 'Editor' : 'Edit model',
            idle,
          );
          expectNoInference(f, graph);
          expect(tester.takeException(), isNull);
        }),
      );
    }

    testWidgets(
      'a mounted Model selector cannot refresh against a live same-ID backend replacement',
      (tester) => tester.runAsync(() async {
        await createRecords();
        final pane = SelectorPane(f);
        await pane.present(tester, graph.session);
        await waitForText(tester, _defaultAgent);
        await chooseSelector(
          tester,
          _defaultPreset,
          'Review model',
          'Model Preset: Review model',
        );
        final old = f.connection;
        final catalog = f.bootstrap.catalog!;
        final installation = catalog.installations.singleWhere(
          (i) => i.metadata.id.value == modelConfigurationPluginId,
        );
        await old.close();
        await old.terminated.timeout(presetWaitBound);
        final replacement = await f.bootstrap.host!.startPlugin(
          pluginId: modelConfigurationPluginId,
          artifactUri: installation.backendArtifactUri!,
          createInfrastructureServices: (connection) {
            final configuration = BackendConfigurationHost(
              connection: connection,
              catalog: catalog,
              installation: installation,
              loadRecords: f.loadCurrentRecords,
            );
            addTearDown(configuration.close);
            final storage = f.bootstrap.createInfrastructureServices!(
              connection,
            );
            addTearDown(f.storage.close);
            return {...storage, backendConfigurationServiceId: configuration};
          },
        );
        addTearDown(replacement.close);
        final activation = await PluginBackendActivation.registerAdvertised(
          connection: replacement,
          capabilities: f.runtime.registry,
          extensions: f.runtime.extensions,
          adapters: createRemoteExtensionAdapters(),
        );
        addTearDown(activation.close);
        final reads = f.reads;
        final row = tester
            .element(find.text('Model Preset: Review model'))
            .findAncestorWidgetOfExactType<Row>()!;
        await tester.tap(
          find.descendant(
            of: find.byWidget(row),
            matching: find.text('Refresh'),
          ),
        );
        await waitForText(tester, 'Model Preset selection is unavailable.');
        expect(
          find.text('Model Preset catalog is unavailable.'),
          findsOneWidget,
        );
        expect(f.reads, reads);
        expect(
          f.storage.calls,
          isEmpty,
          reason: 'The old presentation never contacted the replacement.',
        );

        // Both services on the exact replacement really are available.
        final context = replacement.defaultConfigurationContext;
        final selections = ModelPresetSelectionServiceClient(
          replacement.channelFor(context, modelPresetSelectionServiceId),
        );
        final presets = ModelPresetCatalogServiceClient(
          replacement.channelFor(context, modelPresetCatalogServiceId),
        );
        final id = graph.session.id.value;
        expect(selectionTuple(await selections.readSessionSelection(id)), (
          id,
          'review',
          2,
        ));
        expect((await presets.readPresets()).presets.map((p) => p.presetId), [
          'edit',
          'review',
        ]);
        expect(
          f.storage.calls,
          contains(projectStorageServiceQueryForSessionId),
        );
        expect(f.reads, reads + 1);
        await chooseSelector(
          tester,
          _defaultAgent,
          'Reviewer',
          'Agent: Reviewer',
        );
        expect(tester.takeException(), isNull);
      }),
    );
  });
}
