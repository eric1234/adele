@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_session_services.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_orchestration/remote_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'support/session_accessory_frontend_fixture.dart';
import 'support/session_content_backend_fixture.dart';

const _library = accessoryProbeLibrary;
const _strategy = 'test.not-chat';
const _owner = 'test.accessory';
const _local = 'test.frontend-only';
const _service = 'fixture.content';
final _observed = RecordTypeId('$_local.definition');
final _unrelated = RecordTypeId('$_local.other');

enum _Observation { live, missing, differentSnapshot, closed }

void main() {
  late Directory temporary;
  late ContentBackendArtifacts compiled;
  late File evc;
  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('accessory-probe-');
    addTearDown(() => temporary.delete(recursive: true));
    compiled = await compileContentBackend(temporary);
    evc = await compileAccessoryProbe(temporary);
  });

  late ExtensionRegistry extensions;
  late ApplicationPluginBootstrap backends;
  late ApplicationFrontendBootstrap frontends;
  late Session current;
  _ProbeSettings? settings;
  late _ProbeSettings writer;
  Session session(String id) => Session(
    id: SessionId(id),
    taskId: TaskId('task'),
    strategyId: OrchestrationStrategyId(_strategy),
  );
  setUp(() {
    current = session('session');
    settings = null;
    extensions = ExtensionRegistry();
    backends = ApplicationPluginBootstrap(CapabilityRegistry(), extensions);
    frontends = ApplicationFrontendBootstrap(
      extensions: extensions,
      backends: backends,
      presentationSettings: () => settings,
      sessionServices: PreparedSessionServices(
        extensions: extensions,
        backends: backends,
        controllerForSession: (_, _) => fail('No execution grant.'),
        inspectActivity: (_, _) => fail('No Inspection grant.'),
        isCurrent: (session) => identical(current, session),
      ),
    );
  });

  Widget host(Session presented) => MaterialApp(
    home: Scaffold(
      body: MainContentHost(
        session: presented,
        extensions: extensions,
        isCurrent: () => identical(current, presented),
      ),
    ),
  );
  Future<void> mount(
    WidgetTester tester, {
    bool owning = true,
    bool localRequestsBackend = false,
    _Observation? observation,
  }) async {
    final owners = <GlobalSettingsService>[];
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        try {
          await frontends.close();
        } finally {
          await backends.close();
          for (final owner in owners) {
            await owner.close();
          }
        }
      });
    });
    await tester.runAsync(() async {
      final root = await temporary.createTemp('installations-');
      for (final id in [_strategy, _owner, _local]) {
        final directory = await Directory('${root.path}/$id').create();
        if (id != _local) {
          await compiled.backend.copy('${directory.path}/backend.aot');
        }
        await evc.copy('${directory.path}/frontend.evc');
        final observes = id == _local && observation != null;
        if (observes) {
          await File('${directory.path}/records.json').writeAsString(
            jsonEncode({
              'schemaVersion': 1,
              'recordTypes': [
                for (final type in [_observed, _unrelated])
                  {
                    'id': type.value,
                    'collection': 'items',
                    'collectionLabel': 'Items',
                    'label': 'Item',
                    'fields': [
                      {
                        'id': 'name',
                        'label': 'Name',
                        'type': 'string',
                        'required': true,
                      },
                    ],
                  },
              ],
            }),
          );
        }
        await File(
          '${directory.path}/adele_plugin.installation.json',
        ).writeAsString(
          jsonEncode({
            'manifestVersion': 1,
            'metadata': {'id': id, 'version': '1', 'displayName': id},
            if (observes) 'recordsSchema': 'records.json',
            'components': {
              if (id != _local) 'backend': {'artifact': 'backend.aot'},
              'frontend': {
                'artifact': 'frontend.evc',
                'presentations': [
                  {
                    'extensionId': '$id.view',
                    'order': 10,
                    'library': _library,
                    if (id == _strategy) ...{
                      'role': 'mainContent',
                      'initialize': 'initialize',
                      'entrypoint': 'buildStrategy',
                      'strategyAffinity': owning
                          ? 'owningBackend'
                          : 'independent',
                    } else ...{
                      'role': 'sessionAccessory',
                      'location': 'execution-configuration',
                      'entrypoint': id == _local
                          ? 'localAccessory'
                          : 'serviceAccessory',
                      if (id == _owner || localRequestsBackend)
                        'backendServices': [_service],
                      if (observes) 'observesRecordTypes': [_observed.value],
                    },
                  },
                  if (observes)
                    {
                      'role': 'sessionAccessory',
                      'extensionId': '$id.empty',
                      'location': 'execution-configuration',
                      'order': 20,
                      'library': _library,
                      'entrypoint': 'emptyAccessory',
                      'observesRecordTypes': [_observed.value],
                    },
                ],
              },
            },
          }),
        );
      }
      await backends.start(
        installationRoot: root.path,
        dartaotruntimeExecutable: compiled.runtime,
        hostArtifactPath: compiled.host.path,
        startupArguments: {
          _owner: ['owner'],
          _strategy: [
            'strategy',
            jsonEncode({
              'extensionPointId': orchestrationStrategyContributions.value,
              'extensionId': '$_strategy.registration',
              'serviceId': remoteOrchestrationServiceId,
              'configurationContext': 'strategy-context',
              'metadata': {'strategyId': _strategy, 'routeId': 'strategy'},
            }),
          ],
        },
      );
      final catalog = backends.catalog!;
      expect(catalog.issues, isEmpty);
      expect(backends.backends, hasLength(2));
      for (final backend in backends.backends) {
        expect(
          backend.state,
          InstalledBackendState.active,
          reason: '${backend.failure}',
        );
      }
      if (observation != null) {
        final storage = await temporary.createTemp('storage-');
        final roots = PlatformStorageRoots(
          operatingSystem: Platform.operatingSystem,
          configurationRoot: '${storage.path}/config',
          localDataRoot: '${storage.path}/data',
          localStateRoot: '${storage.path}/state',
          cacheRoot: '${storage.path}/cache',
        );
        _ProbeSettings create(PreparedPluginCatalog snapshot) {
          final owner = _ProbeSettings(
            catalog: snapshot.settings,
            records: snapshot.records,
            roots: roots,
          );
          owners.add(owner);
          return owner;
        }

        writer = create(catalog);
        if (observation != _Observation.missing) {
          settings = create(
            observation == _Observation.differentSnapshot
                ? await PreparedPluginCatalog.discover(root.path)
                : catalog,
          );
          if (observation == _Observation.closed) await settings!.close();
        }
      }
      await frontends.start(catalog);
      expect(frontends.generations, hasLength(3));
      for (final frontend in frontends.generations) {
        expect(
          frontend.state,
          InstalledFrontendState.active,
          reason: '${frontend.failure}',
        );
      }
    });
    await tester.pumpWidget(host(current));
    await tester.pumpAndSettle();
    expect(find.text('Non-Chat strategy'), findsOneWidget);
  }

  PluginBackendConnection connection(String id) => backends.backends
      .singleWhere((entry) => entry.installation.metadata.id.value == id)
      .connection!;

  testWidgets('independent compiled pane cannot place Session accessories', (
    tester,
  ) async {
    await mount(tester, owning: false);
    expect(find.text('Local session'), findsNothing);
    expect(find.text('Service session'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compiled accessories receive Session identity and only declared owning-backend service',
    (tester) async {
      await mount(tester, localRequestsBackend: true);
      expect(find.text('Local session'), findsOneWidget);
      expect(find.text('Service session'), findsOneWidget);
      final runtime = _runtime(tester, 'Service session');
      final local = _runtime(tester, 'Local session');
      await _withBackend(tester, () async {
        expectSync(await _query(local, 'first'), [false, null]);
        expectSync(await _query(runtime, 'first'), [
          true,
          'owner|session/first|first content',
        ]);
        expectSync(await _query(runtime, 'first', service: 'fixture.private'), [
          false,
          null,
        ]);
        // Both backends really serve the same route. The accessory must not inherit
        // the strategy's channel/context or dispatch an undeclared request.
        final foreign = connection(_strategy);
        expectSync(await contentBackendControl(foreign, 'snapshot'), isEmpty);
        expectSync(
          await foreign
              .channelFor(foreign.defaultConfigurationContext, _service)
              .request('read', {
                'sessionId': 'session',
                'occurrenceId': 'first',
              }),
          'strategy|session/first|first content',
        );
        expectSync(
          await contentBackendControl(connection(_owner), 'snapshot'),
          [
            {
              'configurationContext': 'default',
              'serviceId': _service,
              'method': 'read',
              'payload': {'sessionId': 'session', 'occurrenceId': 'first'},
              'hostInvocationContext': null,
            },
          ],
        );
      });
      expect(tester.takeException(), isNull);
    },
  );

  Object? invoke(Runtime runtime, String name) =>
      copyStructuredBridgeData(runtime.executeLib(_library, name));
  Future<RecordView> create(
    WidgetTester tester,
    String id, {
    RecordTypeId? type,
  }) async => (await tester.runAsync(
    () => writer.createRecord(type ?? _observed, ConfigurationRecordId(id), {
      'name': 'Private',
    }),
  ))!;

  testWidgets(
    'compiled frontend-only observers receive scoped acknowledgements from another owner without reads or backend calls',
    (tester) async {
      await mount(tester, observation: _Observation.live);
      final local = _runtime(tester, 'Local session');
      expect(invoke(_runtime(tester, 'Service session'), 'listen'), isFalse);
      expect(invoke(local, 'listen'), isTrue);
      expect(invoke(local, 'listen'), isTrue);
      await tester.pumpWidget(host(current));
      expect(_runtime(tester, 'Local session'), same(local));
      expect(invoke(local, 'count'), 0);
      await create(tester, 'other', type: _unrelated);
      await tester.pumpAndSettle();
      expect(invoke(local, 'count'), 0);
      expect(find.textContaining('Observed'), findsNothing);
      final created = await create(tester, 'one');
      expect(invoke(local, 'count'), 0);
      await tester.pumpAndSettle();
      expect(invoke(local, 'count'), 1);
      expect(find.text('Observed 1'), findsOneWidget);
      final updated = (await tester.runAsync(
        () => writer.updateRecord(created, {'name': 'Updated'}),
      ))!;
      await tester.pumpAndSettle();
      expect(invoke(local, 'count'), 2);
      await tester.runAsync(() => writer.deleteRecord(updated));
      await tester.pumpAndSettle();
      expect(invoke(local, 'count'), 3);
      expect(find.text('Observed 3'), findsOneWidget);
      invoke(local, 'remove');
      invoke(local, 'remove');
      await create(tester, 'two');
      await create(tester, 'three');
      await tester.pumpAndSettle();
      expect(find.text('Observed 4'), findsOneWidget);
      expect(invoke(local, 'count'), 3);
      expect(settings!.reads, 0);
      await _withBackend(tester, () async {
        for (final id in [_owner, _strategy]) {
          expectSync(
            await contentBackendControl(connection(id), 'snapshot'),
            isEmpty,
          );
        }
        expectSync(await _query(local, 'first'), [false, null]);
      });
      expect(tester.takeException(), isNull);
    },
  );

  for (final unavailable in [
    _Observation.missing,
    _Observation.differentSnapshot,
    _Observation.closed,
  ]) {
    testWidgets('$unavailable denies observation and cannot upgrade later', (
      tester,
    ) async {
      await mount(tester, observation: unavailable);
      final local = _runtime(tester, 'Local session');
      expect(invoke(local, 'listen'), isFalse);
      settings = writer;
      expect(invoke(local, 'listen'), isFalse);
      await create(tester, 'one');
      await tester.pumpAndSettle();
      expect(invoke(local, 'count'), 0);
      expect(invoke(local, 'currentId'), 'session');
      expect(find.textContaining('Observed'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'failed interpreted callback retires just its presentation after acknowledgement',
    (tester) async {
      await mount(tester, observation: _Observation.live);
      final local = _runtime(tester, 'Local session');
      expect(invoke(local, 'listenBroken'), isTrue);
      final record = await create(tester, 'one');
      await tester.pumpAndSettle();
      expect(find.text('Frontend unavailable.'), findsOneWidget);
      expect(find.text('Observed 1'), findsOneWidget);
      await tester.runAsync(() => writer.deleteRecord(record));
      await tester.pumpAndSettle();
      expect(find.text('Observed 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final departure in [
    'Session switch',
    'registration',
    'generation',
    'retention',
    'owner close',
    'owner replacement',
    'unmount',
  ]) {
    testWidgets('$departure fences queued compiled notifications', (
      tester,
    ) async {
      await mount(tester, observation: _Observation.live);
      final original = current;
      final old = _runtime(tester, 'Local session');
      expect(invoke(old, 'listen'), isTrue);
      await create(tester, 'one');
      final generation = frontends.generations.singleWhere(
        (g) => g.installation.metadata.id.value == _local,
      );
      switch (departure) {
        case 'Session switch':
          current = session('other');
        case 'registration':
          await generation.retire(
            sessionAccessoryContributions,
            ExtensionId('$_local.view'),
          );
        case 'generation':
          await tester.runAsync(generation.close);
        case 'retention':
          frontends.retainPresentations();
        case 'owner close':
          await tester.runAsync(settings!.close);
        case 'owner replacement':
          settings = writer;
        case 'unmount':
          await tester.pumpWidget(const SizedBox.shrink());
      }
      await tester.pump();
      expect(invoke(old, 'count'), 0);
      expect(invoke(old, 'listen'), isFalse);
      if (departure == 'retention') {
        expect(invoke(old, 'currentId'), 'session');
        frontends.releasePresentations();
      }
      if (departure == 'Session switch') {
        await tester.pumpWidget(host(current));
        current = original;
        await tester.pumpWidget(host(current));
        await tester.pumpAndSettle();
        final fresh = _runtime(tester, 'Local session');
        expect(fresh, isNot(same(old)));
        await create(tester, 'two');
        expect(invoke(fresh, 'listen'), isTrue);
        await tester.pumpAndSettle();
        expect(invoke(fresh, 'count'), 0);
        await create(tester, 'three');
        await tester.pumpAndSettle();
        expect(invoke(fresh, 'count'), 1);
        expect(invoke(old, 'count'), 0);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final departure in [
    'Session switch',
    'accessory retirement',
    'backend replacement',
  ]) {
    testWidgets(
      '$departure fences pending and subsequent compiled accessory reads',
      (tester) async {
        await mount(tester);
        final old = _runtime(tester, 'Service session');
        final owner = connection(_owner);
        final key = {'key': 'session/held-navigation'};
        await _withBackend(tester, () async {
          final pending = _query(old, 'held-navigation');
          await contentBackendControl(owner, 'wait', key);
          switch (departure) {
            case 'Session switch':
              // The previous Session's subtree has not been replaced yet.
              current = session('other');
            case 'accessory retirement':
              await frontends.generations
                  .singleWhere(
                    (g) => g.installation.metadata.id.value == _owner,
                  )
                  .registrations
                  .single
                  .close();
            case 'backend replacement':
              await owner.close();
          }
          if (!owner.isClosed) {
            await contentBackendControl(owner, 'release', key);
          }
          expectSync(await pending, [false, null]);
          if (departure == 'backend replacement') {
            final replacement = await backends.host!.startPlugin(
              pluginId: _owner,
              artifactUri: compiled.backend.uri,
              arguments: ['replacement'],
            );
            expectSync(await _query(old, 'first'), [false, null]);
            expectSync(
              await contentBackendControl(replacement, 'snapshot'),
              isEmpty,
            );
          } else {
            expectSync(
              () => old.executeLib(_library, 'currentId'),
              throwsA(anything),
            );
            expectSync(await _query(old, 'first'), [false, null]);
            expectSync(
              await contentBackendControl(owner, 'snapshot'),
              hasLength(1),
            );
          }
          expectSync(
            await contentBackendControl(connection(_strategy), 'snapshot'),
            isEmpty,
          );
        });
        if (departure == 'Session switch') {
          await tester.pumpWidget(host(current));
          await tester.pumpAndSettle();
          expect(find.text('Local other'), findsOneWidget);
          expect(find.text('Service other'), findsOneWidget);
          final fresh = _runtime(tester, 'Service other');
          expect(fresh, isNot(same(old)));
          await _withBackend(tester, () async {
            expectSync(await _query(fresh, 'first'), [
              true,
              'owner|other/first|other content',
            ]);
            expectSync(await _query(old, 'first'), [false, null]);
          });
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}

final class _ProbeSettings extends GlobalSettingsService {
  _ProbeSettings({
    required super.catalog,
    required super.roots,
    required super.records,
  });
  int reads = 0;

  @override
  Future<RecordCollectionView> loadRecords(RecordCollectionId collection) {
    reads++;
    return super.loadRecords(collection);
  }

  @override
  Future<StartupRecordsView> loadCurrentRecords(
    PreparedPluginCatalog prepared,
    PreparedPluginInstallation installation,
  ) {
    reads++;
    return super.loadCurrentRecords(prepared, installation);
  }
}

Runtime _runtime(WidgetTester tester, String text) => tester
    .widget<$StatelessWidget$bridge>(
      find.ancestor(
        of: find.text(text),
        matching: find.byWidgetPredicate(
          (widget) => widget is $StatelessWidget$bridge,
        ),
      ),
    )
    .$runtime;

// AOT replies arrive on the I/O queue; the mounted bridge settles futures in
// the widget's test zone. Drive both, bounded by the same fixture deadline.
Future<void> _withBackend(
  WidgetTester tester,
  Future<void> Function() work,
) async {
  await tester.runAsync(() async {
    var done = false;
    final result = work()
        .timeout(const Duration(seconds: 10))
        .whenComplete(() => done = true);
    result.ignore();
    while (!done) {
      await Future<void>(() {});
      await tester.pump();
    }
    await result;
  });
}

Future<Object?> _query(
  Runtime runtime,
  String occurrence, {
  String service = _service,
}) async {
  final operation =
      runtime.executeLib(_library, 'query', [
            $String(service),
            $String(occurrence),
          ])
          as $Future;
  return copyStructuredBridgeData(
    await operation.$value.timeout(const Duration(seconds: 10)),
  );
}
