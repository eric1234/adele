import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_settings_host/adele_settings_host.dart';
import 'package:flutter/foundation.dart' show FlutterError, FlutterErrorDetails;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';

void main() {
  const workerName = 'dev.adele.global-settings-owner';
  final owner = SettingOwnerId('dev.example.settings');
  final enabled = SettingId('${owner.value}.enabled');
  final limit = SettingId('${owner.value}.limit');
  final text = SettingId('${owner.value}.text');
  final mode = SettingId('${owner.value}.mode');
  final catalog = SettingsCatalog([
    SettingDefinition(
      id: enabled,
      owner: owner,
      label: 'Enabled',
      category: 'General',
      section: 'Display',
      type: const BooleanSettingType(),
      defaultValue: false,
    ),
    SettingDefinition(
      id: limit,
      owner: owner,
      label: 'Limit',
      category: 'General',
      section: 'Display',
      type: IntegerSettingType(minimum: 1, maximum: 10),
      defaultValue: 4,
    ),
    SettingDefinition(
      id: text,
      owner: owner,
      label: 'Text',
      category: 'General',
      section: 'Display',
      type: const StringSettingType(),
      defaultValue: '',
    ),
    SettingDefinition(
      id: mode,
      owner: owner,
      label: 'Mode',
      category: 'General',
      section: 'Display',
      type: EnumSettingType([
        SettingEnumOption('brief'),
        SettingEnumOption('detailed'),
      ]),
      defaultValue: 'brief',
    ),
  ]);
  late Directory temporary;
  late PlatformStorageRoots roots;
  late GlobalSettingsService service;
  late File file;

  GlobalSettingsService createOwner({
    SettingsCatalog? settings,
    RecordCatalog? records,
    PlatformStorageRoots? storage,
  }) {
    final result = GlobalSettingsService(
      catalog: settings ?? catalog,
      roots: storage ?? roots,
      records: records,
    );
    addTearDown(result.close);
    return result;
  }

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('adele-settings-service-');
    roots = PlatformStorageRoots(
      operatingSystem: Platform.operatingSystem,
      configurationRoot: '${temporary.path}/config',
      localStateRoot: '${temporary.path}/state',
      localDataRoot: '${temporary.path}/data',
      cacheRoot: '${temporary.path}/cache',
    );
    addTearDown(() => temporary.deleteSync(recursive: true));
    service = createOwner();
    file = File(service.filePath);
  });

  void seed(String source) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(source);
  }

  void expectValue(
    GlobalSettingsView view,
    SettingId id,
    Object value,
    SettingValueSource source,
  ) {
    expect(view.failures.containsKey(id), isFalse);
    final actual = view.values[id]!;
    expect(actual.value, value);
    expect(actual.source, source);
    expect(actual.hasGlobalOverride, source == SettingValueSource.global);
  }

  test(
    'load resolves immutable defaults off the UI isolate without artifacts',
    () async {
      // These overrides do not cross the isolate boundary. A store load on the
      // caller would fail rather than silently performing synchronous UI I/O.
      final view = await IOOverrides.runZoned(
        service.load,
        createFile: (_) => throw StateError('File access on the UI isolate.'),
      );
      expect(service.catalog, same(catalog));
      expect(view.catalog, same(catalog));
      expect(service.filePath, '${roots.configurationRoot}/settings.toml');
      expectValue(view, enabled, false, SettingValueSource.defaultValue);
      expectValue(view, limit, 4, SettingValueSource.defaultValue);
      expect(view.failures, isEmpty);
      expect(() => view.values.clear(), throwsUnsupportedError);
      expect(
        () => view.failures[enabled] = StateError('fake'),
        throwsUnsupportedError,
      );
      final reset = await service.reset(view, enabled);
      expectValue(reset, enabled, false, SettingValueSource.defaultValue);
      expect(temporary.listSync(), isEmpty);
    },
  );

  test(
    'an empty catalog still reports an unreadable configuration file',
    () async {
      final empty = createOwner(settings: SettingsCatalog([]));
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync([0xff]);
      await expectLater(empty.load(), throwsFormatException);
      expect(file.readAsBytesSync(), [0xff]);
    },
  );

  test(
    'the core Run limit uses global provenance and changes only on restart',
    () async {
      const legacy =
          '"dev.adele.plugin.chat-strategy.max-model-invocations" = 2 # keep\n';
      seed(legacy);
      final id = coreMaxModelInvocationsSetting.id;
      late GlobalSettingsService settings;
      Future<AdeleRuntime> start() async {
        final runtime = AdeleRuntime();
        addTearDown(runtime.close);
        runtime.plugins.configureSettingsLoader((catalog) {
          settings = createOwner(settings: applicationSettingsCatalog(catalog));
          return settings.loadStartupSettings(catalog);
        });
        await runtime.plugins.start(installationRoot: '');
        return runtime;
      }

      final first = await start();
      expect(first.maxModelInvocations, 80);
      final view = await settings.load();
      expect(
        view.catalog.definitions.single,
        same(coreMaxModelInvocationsSetting),
      );
      expectValue(view, id, 80, SettingValueSource.defaultValue);
      expect(file.readAsStringSync(), legacy);

      final saved = await settings.save(view, id, 3);
      expectValue(saved, id, 3, SettingValueSource.global);
      expect(file.readAsStringSync(), contains(legacy));
      expect(first.maxModelInvocations, 80);
      await first.close();
      final second = await start();
      expect(second.maxModelInvocations, 3);

      seed('$legacy"$id" = 0\n');
      final invalid = await settings.load();
      expect(invalid.failures[id], isA<InvalidSettingOverride>());
      expect(second.maxModelInvocations, 3);
      await second.close();
      final third = await start();
      expect(
        () => third.maxModelInvocations,
        throwsA(isA<ModelInvocationLimitUnavailable>()),
      );
      final reset = await settings.reset(await settings.load(), id);
      expectValue(reset, id, 80, SettingValueSource.defaultValue);
      expect(file.readAsStringSync(), legacy);
      expect(
        third.configuredMaxModelInvocations,
        isNull,
        reason: 'Repair also requires a restart.',
      );
    },
    skip: !Platform.isLinux,
  );

  test('child isolates cannot create independent writer owners', () async {
    expect(await _rejectChildOwner(catalog, roots), isTrue);
  });

  test(
    'owners share one worker and final close waits for its ownership release',
    () async {
      await service.load();
      final port = IsolateNameServer.lookupPortByName(workerName);
      expect(port, isNotNull);
      final other = createOwner();
      await other.load();
      expect(IsolateNameServer.lookupPortByName(workerName), port);
      await service.close();
      expect(IsolateNameServer.lookupPortByName(workerName), port);
      await other.close();
      expect(IsolateNameServer.lookupPortByName(workerName), isNull);
      final successor = createOwner();
      await successor.load();
      expect(IsolateNameServer.lookupPortByName(workerName), isNot(port));
      await successor.close();
      expect(IsolateNameServer.lookupPortByName(workerName), isNull);
    },
  );

  test(
    'an independent root owner rejects worker startup and settles load and close',
    () async {
      await service.close();
      final blocker = ReceivePort();
      addTearDown(blocker.close);
      expect(
        IsolateNameServer.registerPortWithName(blocker.sendPort, workerName),
        isTrue,
      );
      addTearDown(() => IsolateNameServer.removePortNameMapping(workerName));
      final rejected = createOwner();
      await expectLater(rejected.load(), throwsStateError);
      await expectLater(rejected.load(), throwsStateError);
      await rejected.close();
      expect(IsolateNameServer.lookupPortByName(workerName), blocker.sendPort);
      IsolateNameServer.removePortNameMapping(workerName);
      expectValue(
        await createOwner().load(),
        enabled,
        false,
        SettingValueSource.defaultValue,
      );
    },
  );

  test(
    'reload invalidates an older view even when bytes are unchanged',
    () async {
      final stale = await service.load();
      final fresh = await service.load();
      await expectLater(
        service.reset(stale, enabled),
        throwsA(isA<ConfigurationConflictException>()),
      );
      expectValue(
        await service.reset(fresh, enabled),
        enabled,
        false,
        SettingValueSource.defaultValue,
      );
      expect(temporary.listSync(), isEmpty);
    },
  );

  for (final invalid in <(String, List<int>)>[
    ('UTF-8', [0xff]),
    ('TOML', utf8.encode('value =\n')),
  ]) {
    test(
      'failed ${invalid.$1} load revokes the previous baseline without repair',
      () async {
        final stale = await service.load();
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(invalid.$2);
        await expectLater(
          service.load(),
          invalid.$1 == 'UTF-8'
              ? throwsFormatException
              : throwsA(
                  isA<Exception>().having(
                    (error) => error.toString(),
                    'native parse error',
                    startsWith('TomlException(parse):'),
                  ),
                ),
        );
        expect(file.readAsBytesSync(), invalid.$2);
        file.deleteSync();
        // Restoring the original absence must not revive a pre-failure token.
        await expectLater(
          service.reset(stale, enabled),
          throwsA(isA<ConfigurationConflictException>()),
        );
        expectValue(
          await service.load(),
          enabled,
          false,
          SettingValueSource.defaultValue,
        );
        expect(Directory(roots.localStateRoot).existsSync(), isFalse);
      },
    );
  }

  test('filesystem load errors do not become an empty/default view', () async {
    Directory(file.path).createSync(recursive: true);
    await expectLater(service.load(), throwsA(isA<FileSystemException>()));
    expect(Directory(file.path).existsSync(), isTrue);
    expect(Directory(roots.localStateRoot).existsSync(), isFalse);
  });

  test(
    'transport send failure settles and does not poison later work',
    () async {
      final view = await service.load();
      final unsendable = ReceivePort();
      addTearDown(unsendable.close);
      await expectLater(
        service.save(view, enabled, unsendable),
        throwsArgumentError,
      );
      expectValue(
        await service.reset(view, enabled),
        enabled,
        false,
        SettingValueSource.defaultValue,
      );
    },
  );

  group('native conditional writes', () {
    test(
      'all scalar types persist, reconstruct and reset with exact provenance',
      () async {
        var view = await service.load();
        final initial = view;
        for (final entry in <(SettingId, Object)>[
          (enabled, true),
          (limit, 9),
          (text, 'first line\nsecond line'),
          (mode, 'detailed'),
        ]) {
          view = await service.save(view, entry.$1, entry.$2);
          expectValue(view, entry.$1, entry.$2, SettingValueSource.global);
        }
        expectValue(initial, enabled, false, SettingValueSource.defaultValue);
        await service.close();
        final reopened = createOwner();
        view = await reopened.load();
        expectValue(view, enabled, true, SettingValueSource.global);
        expectValue(view, limit, 9, SettingValueSource.global);
        expectValue(
          view,
          text,
          'first line\nsecond line',
          SettingValueSource.global,
        );
        expectValue(view, mode, 'detailed', SettingValueSource.global);
        view = await reopened.save(view, enabled, false);
        expectValue(view, enabled, false, SettingValueSource.global);
        expect(file.readAsStringSync(), contains('"${enabled.value}" = false'));
        view = await reopened.reset(view, enabled);
        expectValue(view, enabled, false, SettingValueSource.defaultValue);
        expect(file.readAsStringSync(), isNot(contains(enabled.value)));
        expect(Directory(roots.localDataRoot).existsSync(), isFalse);
        expect(Directory(roots.cacheRoot).existsSync(), isFalse);
        expect(file.parent.listSync().map((entry) => entry.path), [file.path]);
      },
    );

    test(
      'comments, unknown structures and unchanged bytes are preserved',
      () async {
        final original =
            '# keep header\n'
            '"${enabled.value}" = false # keep inline\n'
            '"dev.absent.values" = [1, 2] # keep unknown\n'
            "[unrelated]\ntext = 'literal'\n";
        seed(original);
        final time = DateTime.utc(2001);
        file.setLastModifiedSync(time);
        var view = await service.load();
        view = await service.save(view, enabled, false);
        expect(file.readAsStringSync(), original);
        expect(file.lastModifiedSync().toUtc(), time);
        expect(Directory(roots.localStateRoot).existsSync(), isFalse);
        view = await service.save(view, enabled, true);
        expect(
          file.readAsStringSync(),
          original.replaceFirst('= false', '= true'),
        );
        await service.reset(view, enabled);
        expect(
          file.readAsStringSync(),
          contains('"dev.absent.values" = [1, 2] # keep unknown'),
        );
        expect(
          file.readAsStringSync(),
          contains("[unrelated]\ntext = 'literal'\n"),
        );
      },
    );

    test(
      'same-owner and cross-owner stale views never silently merge',
      () async {
        final other = createOwner();
        final first = await service.load();
        final second = await other.load();
        await expectLater(other.save(first, limit, 7), throwsArgumentError);
        final winner = service.save(first, enabled, true);
        final rejected = expectLater(
          other.save(second, limit, 7),
          throwsA(isA<ConfigurationConflictException>()),
        );
        final saved = await winner;
        await rejected;
        expectValue(saved, enabled, true, SettingValueSource.global);
        expectValue(saved, limit, 4, SettingValueSource.defaultValue);
        await expectLater(
          service.reset(first, enabled),
          throwsA(isA<ConfigurationConflictException>()),
        );
        expect(file.readAsStringSync(), '"${enabled.value}" = true\n');
        await service.close();
        var refreshed = await other.load();
        refreshed = await other.save(refreshed, limit, 7);
        expectValue(refreshed, enabled, true, SettingValueSource.global);
        expectValue(refreshed, limit, 7, SettingValueSource.global);
      },
    );

    test(
      'external changes conflict even for no-op saves, without edited publication',
      () async {
        seed('"${enabled.value}" = false\n');
        final before = await service.load();
        final external = '${file.readAsStringSync()}external = 1 # keep\n';
        file.writeAsStringSync(external);
        await expectLater(
          service.save(before, enabled, false),
          throwsA(isA<ConfigurationConflictException>()),
        );
        await expectLater(
          service.save(before, enabled, true),
          throwsA(isA<ConfigurationConflictException>()),
        );
        expectValue(before, enabled, false, SettingValueSource.global);
        expect(file.readAsStringSync(), external);
        final reloaded = await service.load();
        final saved = await service.save(reloaded, enabled, true);
        expectValue(saved, enabled, true, SettingValueSource.global);
        expect(file.readAsStringSync(), contains('external = 1 # keep'));
      },
    );

    test(
      'invalid edits and I/O save failures leave disk and published view unchanged',
      () async {
        final before = await service.load();
        await expectLater(
          service.save(before, limit, 20),
          throwsA(isA<InvalidSettingValue>()),
        );
        await expectLater(
          service.save(before, mode, 'unknown'),
          throwsA(isA<InvalidSettingValue>()),
        );
        File(roots.localStateRoot).writeAsStringSync('not a directory');
        await expectLater(
          service.save(before, enabled, true),
          throwsA(isA<FileSystemException>()),
        );
        expect(file.existsSync(), isFalse);
        expectValue(before, enabled, false, SettingValueSource.defaultValue);
        File(roots.localStateRoot).deleteSync();
        expectValue(
          await service.save(before, enabled, true),
          enabled,
          true,
          SettingValueSource.global,
        );
      },
    );

    test(
      'invalid supported scalars remain failures and can be explicitly reset',
      () async {
        seed('"${enabled.value}" = "wrong type"\n"${limit.value}" = 99\n');
        var view = await service.load();
        expect(view.values.containsKey(enabled), isFalse);
        expect(view.failures[enabled], isA<InvalidSettingOverride>());
        expect(view.failures[limit], isA<InvalidSettingOverride>());
        expectValue(view, mode, 'brief', SettingValueSource.defaultValue);
        await expectLater(
          service.save(view, enabled, true),
          throwsA(isA<InvalidSettingOverride>()),
        );
        view = await service.reset(view, enabled);
        expectValue(view, enabled, false, SettingValueSource.defaultValue);
        expect(view.failures[limit], isA<InvalidSettingOverride>());
        view = await service.save(view, limit, 8);
        expectValue(view, limit, 8, SettingValueSource.global);
        expect(view.failures, isEmpty);
      },
    );

    for (final source in [
      '[true]',
      '{ value = true }',
      '1979-05-27T07:32:00Z',
    ]) {
      test(
        'unsupported $source cannot be silently repaired or reset',
        () async {
          final original = '"${enabled.value}" = $source # keep\n';
          seed(original);
          final view = await service.load();
          expect(view.failures[enabled], isA<InvalidSettingOverride>());
          await expectLater(
            service.save(view, enabled, true),
            throwsA(isA<InvalidSettingOverride>()),
          );
          await expectLater(
            service.reset(view, enabled),
            throwsA(isA<InvalidSettingOverride>()),
          );
          expect(file.readAsStringSync(), original);
          expect(Directory(roots.localStateRoot).existsSync(), isFalse);
        },
      );
    }

    test(
      'close fences immediately, drains admitted edits and permits a fresh lease',
      () async {
        final view = await service.load();
        final saving = service.save(view, enabled, true);
        final loading = service.load();
        final closing = service.close();
        expect(service.close(), same(closing));
        final successor = createOwner();
        await expectLater(service.load(), throwsStateError);
        await expectLater(service.save(view, limit, 8), throwsStateError);
        await expectLater(service.reset(view, enabled), throwsStateError);
        expectValue(await saving, enabled, true, SettingValueSource.global);
        expectValue(await loading, enabled, true, SettingValueSource.global);
        await closing;
        expectValue(
          await successor.load(),
          enabled,
          true,
          SettingValueSource.global,
        );
        await successor.close();
        expectValue(
          await createOwner().load(),
          enabled,
          true,
          SettingValueSource.global,
        );
      },
    );

    test(
      'close drains a lock-blocked native save without blocking the caller',
      () async {
        final view = await service.load();
        final lock = File(
          '${roots.localStateRoot}/configuration/settings.lock',
        );
        lock.parent.createSync(recursive: true);
        final helper = File(
          'test/support/settings_lock.dart',
        ).copySync('${temporary.path}/settings_lock.dart');
        final process = await Process.start(
          '${Platform.environment['FLUTTER_ROOT']!}/bin/cache/dart-sdk/bin/dart',
          [helper.path, lock.path],
          workingDirectory: temporary.path,
        );
        addTearDown(() async {
          process.kill();
          await process.exitCode;
        });
        final stderr = process.stderr.transform(utf8.decoder).join();
        expect(
          await process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first,
          'locked',
        );
        final saving = service.save(view, enabled, true);
        var closed = false;
        final closing = service.close().then((_) => closed = true);
        await expectLater(service.load(), throwsStateError);
        // The main isolate keeps processing while the worker waits on the actual
        // process lock. Closing must not kill that admitted transaction.
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(file.existsSync(), isFalse);
        expect(IsolateNameServer.lookupPortByName(workerName), isNotNull);
        process.stdin.writeln('release');
        await process.stdin.flush();
        expect(await process.exitCode, 0, reason: await stderr);
        expectValue(await saving, enabled, true, SettingValueSource.global);
        await closing;
        expect(closed, isTrue);
        expect(IsolateNameServer.lookupPortByName(workerName), isNull);
        expect(file.readAsStringSync(), '"${enabled.value}" = true\n');
      },
    );

    test('file symlinks remain explicit write failures', () async {
      final target = File('${temporary.path}/managed.toml')
        ..writeAsStringSync('"${enabled.value}" = false\n');
      file.parent.createSync(recursive: true);
      Link(file.path).createSync(target.path);
      final view = await service.load();
      await expectLater(
        service.save(view, enabled, true),
        throwsA(isA<ConfigurationSymlinkException>()),
      );
      expectValue(view, enabled, false, SettingValueSource.global);
      expect(Link(file.path).existsSync(), isTrue);
      expect(target.readAsStringSync(), '"${enabled.value}" = false\n');
    });
  }, skip: !Platform.isLinux);

  test(
    'published model presets persist by ID and respect record revisions',
    () async {
      const plugin = 'dev.adele.plugin.model-configuration';
      final installation = Directory(
        '${temporary.path}/installed/model-configuration',
      );
      await publishStockPluginInstallation(
        repositoryRoot: Directory.current.parent,
        installationDirectory: installation,
        pluginId: plugin,
        displayName: 'Model Configuration',
      );
      final prepared = await PreparedPluginCatalog.discover(
        installation.parent.path,
      );
      expect(prepared.issues.single.isRunModelPreferenceSourceIssue, isTrue);
      final presets = createOwner(
        settings: prepared.settings,
        records: prepared.records,
      );
      final collection = RecordCollectionId('model-presets');
      final type = RecordTypeId('$plugin.preset');
      Future<List<RecordView>> reload() async {
        final view = await presets.loadRecords(collection);
        expect(view.diagnostics, isEmpty);
        return view.records;
      }

      expect(await reload(), isEmpty);
      expect(temporary.listSync().map((entry) => entry.path), [
        installation.parent.path,
      ]);

      final first = ConfigurationRecordId('first');
      final second = ConfigurationRecordId('second');
      const model = {
        'provider-id': 'dev.example.provider.work-01',
        'model-id': 'Team-A/Research:V2',
      };
      const minimal = {'name': 'Research', 'model': model};
      const none = {
        'name': 'Quick research',
        'model': model,
        'description': 'Quick lookup',
        'reasoning-effort': 'none',
      };
      final reference = {...model};
      await expectLater(
        presets.createRecord(type, first, {...minimal, 'name': '  '}),
        throwsA(
          isA<InvalidRecordValue>().having(
            (e) => e.fieldId,
            'field',
            RecordFieldId('name'),
          ),
        ),
      );
      expect(
        Directory(presets.collectionPath(collection)).existsSync(),
        isFalse,
      );
      final creating = presets.createRecord(type, first, {
        ...minimal,
        'model': reference,
      });
      // Admission captures the whole value before queuing I/O.
      reference.clear();
      final created = await creating;
      expect(created.values, minimal);
      expect((created.values['model'] as Map).clear, throwsUnsupportedError);
      await presets.createRecord(type, second, none);
      final directory = presets.collectionPath(collection);
      final firstFile = File('$directory/research.toml');
      final secondFile = File('$directory/quick-research.toml');
      final siblingBytes = secondFile.readAsBytesSync();

      const unknown = '[future]\nlabels = ["retain"] # hand-edited\n';
      final external = '${firstFile.readAsStringSync()}\n$unknown';
      firstFile.writeAsStringSync(external);
      const edited = {
        'name': 'Deep research',
        'model': {
          'provider-id': 'dev.example.provider.lab-02',
          'model-id': 'Lab-B/Experimental:V3+Preview',
        },
        'reasoning-effort': 'xhigh',
      };
      await expectLater(
        presets.updateRecord(created, edited),
        throwsA(isA<ConfigurationConflictException>()),
      );
      expect(firstFile.readAsStringSync(), external);

      var loaded = await reload();
      expect(loaded.map((record) => record.id), [first, second]);
      expect(loaded.first.values, minimal);
      expect(loaded.last.values, none);
      await expectLater(
        presets.updateRecord(loaded.first, {
          ...edited,
          'model': {
            ...edited['model']! as Map<String, String>,
            'provider-id': 'Not a public ID',
          },
        }),
        throwsA(
          isA<InvalidRecordValue>()
              .having((e) => e.fieldId, 'field', RecordFieldId('model'))
              .having((e) => e.message, 'violation', contains('provider-id')),
        ),
      );
      await expectLater(
        presets.updateRecord(loaded.first, {
          ...edited,
          'model': {'provider-id': 'dev.example.provider.lab-02'},
        }),
        throwsA(
          isA<InvalidRecordValue>().having(
            (e) => e.fieldId,
            'field',
            RecordFieldId('model'),
          ),
        ),
      );
      await expectLater(
        presets.updateRecord(loaded.first, {
          ...edited,
          'reasoning-effort': 'turbo',
        }),
        throwsA(
          isA<InvalidRecordValue>().having(
            (error) => error.fieldId,
            'field',
            RecordFieldId('reasoning-effort'),
          ),
        ),
      );
      expect(firstFile.readAsStringSync(), external);
      await presets.updateRecord(loaded.first, edited);
      expect(firstFile.readAsStringSync(), contains(unknown));
      loaded = await reload();
      expect(loaded.map((record) => record.id), [first, second]);
      expect(loaded.first.values, edited);
      await presets.deleteRecord(loaded.first);
      expect(firstFile.existsSync(), isFalse);
      expect(secondFile.readAsBytesSync(), siblingBytes);
      final sibling = (await reload()).single;
      expect(sibling.id, second);
      expect(sibling.values, none);
      await presets.deleteRecord(sibling);
      expect(await reload(), isEmpty);
    },
    skip: !Platform.isLinux,
  );

  group('configuration records', () {
    final collection = RecordCollectionId('jobs');
    final type = RecordTypeId('${owner.value}.job');
    final first = ConfigurationRecordId('first');
    final second = ConfigurationRecordId('second');
    final records = RecordCatalog([
      RecordTypeDefinition(
        id: type,
        owner: PluginId(owner.value),
        collection: collection,
        collectionLabel: 'Jobs',
        label: 'Job',
        fields: [
          RecordFieldDefinition(
            id: RecordFieldId('name'),
            label: 'Name',
            type: const StringSettingType(),
            required: true,
          ),
          RecordFieldDefinition(
            id: RecordFieldId('enabled'),
            label: 'Enabled',
            type: const BooleanSettingType(),
            required: false,
          ),
          RecordFieldDefinition(
            id: RecordFieldId('count'),
            label: 'Count',
            type: IntegerSettingType(minimum: 0, maximum: 10),
            required: false,
          ),
          RecordFieldDefinition(
            id: RecordFieldId('mode'),
            label: 'Mode',
            type: EnumSettingType([
              SettingEnumOption('brief'),
              SettingEnumOption('detailed'),
            ]),
            required: false,
          ),
        ],
      ),
    ]);
    late GlobalSettingsService recordService;

    setUp(() => recordService = createOwner(records: records));

    File recordFile(ConfigurationRecordId id) =>
        File('${recordService.collectionPath(collection)}/${id.value}.toml');

    String recordSource(
      ConfigurationRecordId id,
      String values, {
      RecordTypeId? recordType,
    }) =>
        'recordVersion = 2\nrecordId = "$id"\nrecordType = "${recordType ?? type}"\n\n'
        '[values]\n$values';

    void seedRecord(ConfigurationRecordId id, String source) {
      recordFile(id).parent.createSync(recursive: true);
      recordFile(id).writeAsStringSync(source);
    }

    int Function() trackJobChanges(GlobalSettingsService observer) {
      var count = 0;
      observer.observeRecordChanges(
        recordTypes: {type},
        onChanged: () {
          count++;
        },
      );
      return () => count;
    }

    group('record change notifications', () {
      test(
        'close immediately retires only live observers of that owner',
        () async {
          final sibling = createOwner(records: records);
          var closed = 0;
          void Function() register(GlobalSettingsService service) =>
              service.observeRecordChanges(
                recordTypes: {type},
                onChanged: () => fail('Closure is not an invalidation.'),
                onOwnerClosed: () => closed++,
              );
          register(sibling);
          register(recordService)();
          final cancel = register(recordService);
          final closing = recordService.close();
          expect(closed, 1);
          cancel();
          await closing;
          await recordService.close();
          expect(closed, 1);
          await sibling.close();
          expect(closed, 2);
        },
      );

      test('requires a nonempty scope in the subscribing catalog', () async {
        var calls = 0;
        void register(GlobalSettingsService observer, Set<RecordTypeId> types) {
          observer.observeRecordChanges(
            recordTypes: types,
            onChanged: () {
              calls++;
            },
          );
        }

        expect(() => register(recordService, {}), throwsArgumentError);
        final unknown = RecordTypeId('${owner.value}.unknown');
        expect(
          () => register(recordService, {type, unknown}),
          throwsA(isA<RecordTypeNotFound>()),
        );
        expect(
          () => register(service, {type}),
          throwsA(isA<RecordTypeNotFound>()),
        );
        expect(temporary.listSync(), isEmpty);
        await recordService.createRecord(type, first, {'name': 'First'});
        expect(calls, 0);
      });

      test(
        'one hint per acknowledgement; a fresh read sees the result',
        () async {
          final reader = createOwner(records: records);
          final reads = <Future<RecordCollectionView>>[];
          recordService.observeRecordChanges(
            recordTypes: {type},
            onChanged: () {
              reads.add(reader.loadRecords(collection));
            },
          );
          expect(reads, isEmpty);
          expect(temporary.listSync(), isEmpty);

          Future<void> expectRead(List<String> names) async {
            final view = await reads.single;
            expect(view.diagnostics, isEmpty);
            expect(view.records.map((record) => record.values['name']), names);
            expect(reads, hasLength(1));
            reads.clear();
          }

          final created = await recordService.createRecord(type, first, {
            'name': 'First',
          });
          await expectRead(['First']);
          final updated = await recordService.updateRecord(created, {
            'name': 'Updated',
          });
          await expectRead(['Updated']);
          final unchanged = await recordService.updateRecord(
            updated,
            updated.values,
          );
          await expectRead(['Updated']);
          await recordService.deleteRecord(unchanged);
          await expectRead([]);
        },
      );

      test(
        'matches the normalized root, collection and captured types across owners',
        () async {
          final sibling = RecordTypeId('${owner.value}.sibling');
          final archived = RecordTypeId('${owner.value}.archived');
          final archive = RecordCollectionId('archive');
          RecordTypeDefinition declaration(
            RecordTypeId id,
            RecordCollectionId group,
          ) => RecordTypeDefinition(
            id: id,
            owner: PluginId(owner.value),
            collection: group,
            collectionLabel: group == collection ? 'Jobs' : 'Archive',
            label: 'Job',
            fields: records.definitions.single.fields,
          );
          PlatformStorageRoots atRoot(String path) => PlatformStorageRoots(
            operatingSystem: Platform.operatingSystem,
            configurationRoot: path,
            localStateRoot: roots.localStateRoot,
            localDataRoot: roots.localDataRoot,
            cacheRoot: roots.cacheRoot,
          );
          final shared = createOwner(
            storage: atRoot('${roots.configurationRoot}/nested/..'),
            records: RecordCatalog([
              declaration(type, collection),
              declaration(sibling, collection),
              declaration(archived, archive),
            ]),
          );
          final isolated = createOwner(
            storage: atRoot('${temporary.path}/other'),
            records: records,
          );
          final remapped = createOwner(
            records: RecordCatalog([declaration(type, archive)]),
          );
          final jobs = trackJobChanges(recordService);
          final otherRoot = trackJobChanges(isolated);
          final otherCollection = trackJobChanges(remapped);
          final types = {type, archived};
          var both = 0;
          shared.observeRecordChanges(
            recordTypes: types,
            onChanged: () {
              both++;
            },
          );
          types
            ..clear()
            ..add(sibling);
          const values = {'name': 'Job'};
          await shared.createRecord(sibling, second, values);
          expect((jobs(), both, otherRoot(), otherCollection()), (0, 0, 0, 0));
          await shared.createRecord(archived, first, values);
          expect((jobs(), both, otherRoot(), otherCollection()), (0, 1, 0, 0));
          await recordService.createRecord(type, first, values);
          expect((jobs(), both, otherRoot(), otherCollection()), (1, 2, 0, 0));
          await isolated.createRecord(type, first, values);
          expect((jobs(), both, otherRoot(), otherCollection()), (1, 2, 1, 0));
          await remapped.createRecord(type, second, values);
          expect((jobs(), both, otherRoot(), otherCollection()), (1, 2, 1, 1));
        },
      );

      test(
        'delivery rechecks cancellation and close without replay to new listeners',
        () async {
          final closingOwner = createOwner(records: records);
          final calls = <String>[];
          late void Function() cancelSelf;
          late void Function() cancelNext;
          late Future<void> closing;
          cancelSelf = recordService.observeRecordChanges(
            recordTypes: {type},
            onChanged: () {
              calls.add('first');
              cancelSelf();
              cancelNext();
              closing = closingOwner.close();
              recordService.observeRecordChanges(
                recordTypes: {type},
                onChanged: () => calls.add('new'),
              );
            },
          );
          cancelNext = recordService.observeRecordChanges(
            recordTypes: {type},
            onChanged: () => calls.add('cancelled'),
          );
          final closed = trackJobChanges(closingOwner);
          final live = trackJobChanges(recordService);
          final saved = await recordService.createRecord(type, first, {
            'name': 'First',
          });
          expect(calls, ['first']);
          expect(closed(), 0);
          expect(live(), 1);
          cancelSelf();
          cancelNext();
          await closing;
          expect(() => trackJobChanges(closingOwner), throwsStateError);
          await recordService.deleteRecord(saved);
          expect(calls, ['first', 'new']);
          expect(closed(), 0);
          expect(live(), 2);
        },
      );

      test(
        'listener failures are redacted and never block the writer or other listeners',
        () async {
          final errors = <FlutterErrorDetails>[];
          final previous = FlutterError.onError;
          FlutterError.onError = errors.add;
          addTearDown(() => FlutterError.onError = previous);
          final release = Completer<void>();
          recordService.observeRecordChanges(
            recordTypes: {type},
            onChanged: () => throw StateError('private synchronous error'),
          );
          final cancel = recordService.observeRecordChanges(
            recordTypes: {type},
            onChanged: () async {
              await release.future;
              throw StateError('private asynchronous error');
            },
          );
          final live = trackJobChanges(recordService);
          final created = await recordService.createRecord(type, first, {
            'name': 'First',
          });
          expect(live(), 1);
          cancel();
          await recordService.deleteRecord(created);
          expect(live(), 2);
          await recordService.close();
          release.complete();
          await service.load();
          expect(errors, hasLength(3));
          for (final error in errors) {
            expect(
              error.exceptionAsString(),
              contains('record change observer'),
            );
            expect(error.toString(), isNot(contains('private')));
          }
        },
      );
    }, skip: !Platform.isLinux);

    group('saved managed presentation authority', () {
      RecordTypeDefinition declaration() => RecordTypeDefinition(
        id: type,
        owner: PluginId(owner.value),
        collection: collection,
        collectionLabel: 'Jobs',
        label: 'Job',
        fields: records.definitions.single.fields,
        credentialSlots: [
          RecordCredentialSlotDefinition(
            id: RecordCredentialSlotId('session'),
            label: 'Session',
            kind: RecordCredentialKind.managed,
            presentation: ExtensionId('${owner.value}.session'),
          ),
          RecordCredentialSlotDefinition(
            id: RecordCredentialSlotId('manual'),
            label: 'Manual',
            kind: RecordCredentialKind.secretText,
          ),
        ],
      );
      final definition = declaration();
      final slot = definition.credentialSlots.first;
      final catalog = RecordCatalog([definition]);
      const values = {'name': 'Identical'};
      late GlobalSettingsService a;
      setUp(() => a = createOwner(records: catalog));

      test(
        'a prewrite fence followed by a conditional failure is not an acknowledgement',
        () async {
          final saved = await a.createRecord(type, first, values);
          final authority = a.savedRecordAuthority(saved, definition, slot)!;
          final changes = trackJobChanges(recordService);
          final external = recordSource(first, 'name = "External"\n');
          // The worker waits for this root-isolate fence after validating the
          // baseline and before entering the conditional file transaction.
          authority.addListener(
            () => recordFile(first).writeAsStringSync(external),
          );
          await expectLater(
            a.updateRecord(saved, {'name': 'Not published'}),
            throwsA(isA<ConfigurationConflictException>()),
          );
          expect(authority.value, isFalse);
          expect(recordFile(first).readAsStringSync(), external);
          expect(changes(), 0);
        },
      );

      test(
        'another owner writing even identical bytes retires just that record',
        () async {
          final b = createOwner(records: catalog);
          final saved = await a.createRecord(type, first, values);
          final sibling = await a.createRecord(type, second, values);
          final original = a.savedRecordAuthority(saved, definition, slot)!;
          final independent = a.savedRecordAuthority(
            sibling,
            definition,
            slot,
          )!;
          final foreign = (await b.loadRecords(collection)).records.first;
          final foreignAuthority = b.savedRecordAuthority(
            foreign,
            definition,
            slot,
          )!;
          final copy = declaration();
          expect(a.savedRecordAuthority(foreign, definition, slot), isNull);
          expect(b.savedRecordAuthority(saved, definition, slot), isNull);
          expect(
            a.savedRecordAuthority(saved, copy, copy.credentialSlots.first),
            isNull,
          );
          expect(
            a.savedRecordAuthority(
              saved,
              definition,
              copy.credentialSlots.first,
            ),
            isNull,
          );
          expect(
            a.savedRecordAuthority(
              saved,
              definition,
              definition.credentialSlots.last,
            ),
            isNull,
          );
          expect(original.value, isTrue);
          final notifications = <bool>[];
          original.addListener(() => notifications.add(original.value));
          await expectLater(
            a.updateRecord(saved, {'name': false}),
            throwsA(isA<InvalidRecordValue>()),
          );
          expect(
            original.value,
            isTrue,
            reason: 'known prewrite validation retains the baseline',
          );

          final replacement = await b.updateRecord(foreign, values);
          final fresh = b.savedRecordAuthority(replacement, definition, slot)!;
          expect(notifications, [false]);
          expect(foreignAuthority.value, isFalse);
          expect(a.savedRecordAuthority(saved, definition, slot), isNull);
          expect(independent.value, isTrue);
          // A still-identical file and another Settings owner's independent
          // worker revision must not resurrect ordinary editing or deletion.
          for (final submit in [
            () => a.updateRecord(saved, values),
            () => a.deleteRecord(saved),
          ]) {
            await expectLater(
              submit(),
              throwsA(isA<ConfigurationConflictException>()),
            );
          }
          await expectLater(
            b.deleteRecord(foreign),
            throwsA(isA<ConfigurationConflictException>()),
          );
          expect(
            fresh.value,
            isTrue,
            reason: 'stale request cannot retire the replacement',
          );
          await b.deleteRecord(replacement);
          expect(fresh.value, isFalse);
          final recreated = await b.createRecord(type, first, values);
          expect(
            b.savedRecordAuthority(recreated, definition, slot)!.value,
            isTrue,
          );
          expect(notifications, [false]);
          expect(a.savedRecordAuthority(saved, definition, slot), isNull);
          expect(independent.value, isTrue);
        },
      );

      test(
        'admitted reload and close fence synchronously, including pending publications',
        () async {
          final firstLoad = a.loadRecords(collection);
          final creating = a.createRecord(type, first, values);
          final latestLoad = a.loadRecords(collection);
          await firstLoad;
          expect(
            a.savedRecordAuthority(await creating, definition, slot),
            isNull,
            reason: 'queued older publication must not outlive a reload',
          );
          final current = (await latestLoad).records.single;
          final currentAuthority = a.savedRecordAuthority(
            current,
            definition,
            slot,
          )!;
          final superseded = a.loadRecords(collection);
          expect(currentAuthority.value, isFalse);
          final last = a.loadRecords(collection);
          expect(
            a.savedRecordAuthority(
              (await superseded).records.single,
              definition,
              slot,
            ),
            isNull,
          );
          final reloaded = (await last).records.single;
          final beforeClose = a.savedRecordAuthority(
            reloaded,
            definition,
            slot,
          )!;
          final saving = a.updateRecord(reloaded, values);
          final closing = a.close();
          expect(beforeClose.value, isFalse);
          expect(
            a.savedRecordAuthority(await saving, definition, slot),
            isNull,
          );
          await closing;
        },
      );

      test(
        'worker conflict and failed reload cannot revive by restoring bytes',
        () async {
          final saved = await a.createRecord(type, first, values);
          final sibling = await a.createRecord(type, second, values);
          final original = a.savedRecordAuthority(saved, definition, slot)!;
          final independent = a.savedRecordAuthority(
            sibling,
            definition,
            slot,
          )!;
          final file = recordFile(first);
          final bytes = file.readAsBytesSync();
          file.writeAsStringSync('# external\n', mode: FileMode.append);
          await expectLater(
            a.updateRecord(saved, values),
            throwsA(isA<ConfigurationConflictException>()),
          );
          file.writeAsBytesSync(bytes);
          expect(original.value, isFalse);
          expect(a.savedRecordAuthority(saved, definition, slot), isNull);
          expect(independent.value, isTrue);
          file.parent.renameSync('${file.parent.path}-moved');
          File(file.parent.path).writeAsStringSync('not a directory');
          final failed = a.loadRecords(collection);
          expect(independent.value, isFalse);
          await expectLater(failed, throwsA(isA<FileSystemException>()));
          expect(a.savedRecordAuthority(sibling, definition, slot), isNull);
        },
      );
    }, skip: !Platform.isLinux);

    test(
      'empty declarations and absent collections create no artifacts',
      () async {
        expect(service.records.definitions, isEmpty);
        expect(recordService.records, same(records));
        expect(
          recordService.collectionPath(collection),
          '${roots.configurationRoot}/jobs',
        );
        await expectLater(service.loadRecords(collection), throwsArgumentError);
        // I/O overrides stay in this isolate. The real worker must do the scan.
        final view = await IOOverrides.runZoned(
          () => recordService.loadRecords(collection),
          createFile: (_) => throw StateError('File access on the UI isolate.'),
          createDirectory: (_) =>
              throw StateError('Directory access on the UI isolate.'),
        );
        expect(view.records, isEmpty);
        expect(view.diagnostics, isEmpty);
        expect(() => view.records.clear(), throwsUnsupportedError);
        expect(() => view.diagnostics.clear(), throwsUnsupportedError);
        expect(temporary.listSync(), isEmpty);
      },
    );

    test(
      'malformed siblings retain attributable diagnostics and bytes',
      () async {
        seedRecord(
          first,
          recordSource(first, 'name = "Healthy"\nunknown = [1, 2]\n'),
        );
        final sources = <String, List<int>>{
          'Bad.toml': utf8.encode(
            recordSource(
              ConfigurationRecordId('bad'),
              'name = "Bad filename"\n',
            ),
          ),
          'broken.toml': utf8.encode('invalid = ['),
          'invalid-utf8.toml': [0xff],
          'invalid-value.toml': utf8.encode(
            recordSource(
              ConfigurationRecordId('invalid-value'),
              'name = true\n',
            ),
          ),
          'missing-name.toml': utf8.encode(
            recordSource(
              ConfigurationRecordId('missing-name'),
              'enabled = false\n',
            ),
          ),
          'notes.txt': utf8.encode('not a record'),
          'unknown.toml': utf8.encode(
            recordSource(
              ConfigurationRecordId('unknown'),
              'name = "Unavailable"\n',
              recordType: RecordTypeId('dev.absent.job'),
            ),
          ),
        };
        for (final entry in sources.entries) {
          File(
            '${recordFile(first).parent.path}/${entry.key}',
          ).writeAsBytesSync(entry.value);
        }
        final healthyBytes = recordFile(first).readAsBytesSync();
        final view = await recordService.loadRecords(collection);
        expect(view.records.single.id, first);
        expect(view.records.single.collection, collection);
        expect(view.records.single.type, type);
        expect(view.records.single.values, {'name': 'Healthy'});
        expect(
          () => view.records.single.values.clear(),
          throwsUnsupportedError,
        );
        expect(view.diagnostics.map((item) => item.fileName), sources.keys);
        expect(view.diagnostics[0].recordId, isNull);
        expect(view.diagnostics[1].recordId, isNull);
        expect(
          RecordCollectionView.occupiesFileName(
            'broken.toml',
            view.records,
            view.diagnostics,
          ),
          isTrue,
        );
        expect(view.diagnostics[1].message, contains('TomlException(parse)'));
        expect(view.diagnostics[2].message, contains('FormatException'));
        expect(view.diagnostics[3].message, contains('InvalidRecordValue'));
        expect(
          view.diagnostics[4].message,
          contains('Required field is missing'),
        );
        expect(view.diagnostics[5].recordId, isNull);
        expect(view.diagnostics[6].message, contains('RecordTypeNotFound'));
        for (final entry in sources.entries) {
          expect(
            File(
              '${recordFile(first).parent.path}/${entry.key}',
            ).readAsBytesSync(),
            entry.value,
          );
        }
        expect(recordFile(first).readAsBytesSync(), healthyBytes);
        expect(Directory(roots.localStateRoot).existsSync(), isFalse);
      },
    );

    test(
      'host revalidates unknown types and invalid fields without writing',
      () async {
        await expectLater(
          recordService.createRecord(RecordTypeId('dev.absent.job'), first, {
            'name': 'Unknown',
          }),
          throwsA(isA<RecordTypeNotFound>()),
        );
        for (final values in <Map<String, Object?>>[
          {},
          {'name': null},
          {'name': true},
          {'name': 'Name', 'enabled': 'true'},
          {'name': 'Name', 'count': -1},
          {'name': 'Name', 'mode': 'unknown'},
        ]) {
          await expectLater(
            recordService.createRecord(type, first, values),
            throwsA(
              isA<InvalidRecordValue>()
                  .having((error) => error.collection, 'collection', collection)
                  .having((error) => error.recordId, 'record ID', first),
            ),
          );
        }
        await expectLater(
          recordService.createRecord(type, first, {
            'name': 'Name',
            'unknown': 1,
          }),
          throwsA(isA<ConfigurationRecordFormatException>()),
        );
        for (final invalid in ['../escape', 'Bad', 'con', 'trailing.']) {
          expect(
            () => recordService.createRecord(
              type,
              ConfigurationRecordId(invalid),
              {'name': 'Name'},
            ),
            throwsFormatException,
          );
        }
        expect((await recordService.loadRecords(collection)).records, isEmpty);
        expect(temporary.listSync(), isEmpty);
      },
    );

    test(
      'collection scan failures reject rather than replacing a valid view',
      () async {
        seedRecord(first, recordSource(first, 'name = "Retained"\n'));
        final before = await recordService.loadRecords(collection);
        recordFile(first).parent.deleteSync(recursive: true);
        final obstruction = File(recordService.collectionPath(collection))
          ..writeAsStringSync('not a directory');
        await expectLater(
          recordService.loadRecords(collection),
          throwsA(isA<FileSystemException>()),
        );
        expect(before.records.single.values, {'name': 'Retained'});
        expect(obstruction.readAsStringSync(), 'not a directory');
        obstruction.deleteSync();
        seedRecord(first, recordSource(first, 'name = "Reloaded"\n'));
        expect(
          (await recordService.loadRecords(collection)).records.single.values,
          {'name': 'Reloaded'},
        );
        expect(Directory(roots.localStateRoot).existsSync(), isFalse);
      },
    );

    test(
      'native creation snapshots input and persists all scalar types off UI',
      () async {
        seed(
          '# scalar and unknown content stay untouched\nunrelated = [1, 2]\n',
        );
        final scalarBytes = file.readAsBytesSync();
        final values = <String, Object?>{
          'name': '',
          'enabled': false,
          'count': 0,
          'mode': 'detailed',
        };
        final creating = IOOverrides.runZoned(
          () => recordService.createRecord(type, first, values),
          createFile: (_) => throw StateError('File access on the UI isolate.'),
          createDirectory: (_) =>
              throw StateError('Directory access on the UI isolate.'),
        );
        values['name'] = 'Changed after admission';
        final created = await creating;
        expect(created.id, first);
        expect(created.collection, collection);
        expect(created.type, type);
        expect(created.values, {
          'name': '',
          'enabled': false,
          'count': 0,
          'mode': 'detailed',
        });
        expect(() => created.values['name'] = 'Edited', throwsUnsupportedError);
        final firstBytes = recordFile(first).readAsBytesSync();
        final other = await recordService.createRecord(type, second, {
          'name': 'Second\nline',
        });
        expect(other.values, {'name': 'Second\nline'});
        expect(recordFile(first).readAsBytesSync(), firstBytes);
        await recordService.close();
        await service.close();
        expect(IsolateNameServer.lookupPortByName(workerName), isNull);
        final reopened = createOwner(records: records);
        final loaded = await reopened.loadRecords(collection);
        expect(loaded.records.map((record) => record.id), [first, second]);
        expect(loaded.records.first.values, created.values);
        expect(loaded.records.last.values, other.values);
        expect(loaded.diagnostics, isEmpty);
        expect(file.readAsBytesSync(), scalarBytes);
        expect(recordFile(first).readAsBytesSync(), firstBytes);
        expect(Directory(roots.localDataRoot).existsSync(), isFalse);
        expect(Directory(roots.cacheRoot).existsSync(), isFalse);
        expect(recordFile(first).parent.listSync(), hasLength(2));
      },
      skip: !Platform.isLinux,
    );

    test(
      'duplicate IDs preserve valid, malformed and unknown-type occupants',
      () async {
        final changes = trackJobChanges(recordService);
        final unknown = ConfigurationRecordId('unknown');
        seedRecord(first, recordSource(first, 'name = "Original"\n'));
        seedRecord(second, 'malformed = [');
        seedRecord(
          unknown,
          recordSource(
            unknown,
            'name = "Unavailable"\n',
            recordType: RecordTypeId('dev.absent.job'),
          ),
        );
        for (final id in [first, second, unknown]) {
          final bytes = recordFile(id).readAsBytesSync();
          await expectLater(
            recordService.createRecord(type, id, {'name': 'Replacement'}),
            throwsA(
              isA<ConfigurationConflictException>().having(
                (error) => error.path,
                'path',
                recordFile(id).path,
              ),
            ),
          );
          expect(recordFile(id).readAsBytesSync(), bytes);
        }
        final view = await recordService.loadRecords(collection);
        expect(view.records.single.values, {'name': 'Original'});
        expect(view.diagnostics.map((item) => item.recordId), [null, unknown]);
        expect(file.existsSync(), isFalse);
        expect(changes(), 0);
      },
      skip: !Platform.isLinux,
    );

    group('record revisions', () {
      Future<void> expectRetired(
        GlobalSettingsService owner,
        RecordView expected, {
        String? observedName,
      }) async {
        final conflict = throwsA(
          isA<ConfigurationConflictException>().having(
            (error) => error.path,
            'record path',
            '${owner.collectionPath(expected.collection)}/${observedName ?? '${expected.id}.toml'}',
          ),
        );
        await expectLater(
          owner.updateRecord(expected, expected.values),
          conflict,
        );
        await expectLater(owner.deleteRecord(expected), conflict);
      }

      test(
        'only Reload can edit the same ID at its renamed location',
        () async {
          final before = await recordService.createRecord(type, first, {
            'name': 'Before',
          });
          await recordService.createRecord(type, second, {'name': 'Sibling'});
          final oldFile = recordFile(first);
          final renamed = oldFile.renameSync(
            '${oldFile.parent.path}/work-job.toml',
          );
          final bytes = renamed.readAsBytesSync();
          await expectRetired(recordService, before);
          expect(renamed.readAsBytesSync(), bytes);
          expect(oldFile.existsSync(), isFalse);

          final loaded = await recordService.loadRecords(collection);
          expect(loaded.diagnostics, isEmpty);
          expect(loaded.records.map((record) => record.id), [first, second]);
          final fresh = loaded.records.first;
          expect(before.fileName, 'first.toml');
          expect(fresh.fileName, 'work-job.toml');
          expect(
            RecordCollectionView.fileNamesClaimingId(
              first,
              loaded.records,
              loaded.diagnostics,
            ),
            ['work-job.toml'],
          );
          expect(
            RecordCollectionView.occupiesFileName(
              'work-job.toml',
              loaded.records,
              loaded.diagnostics,
            ),
            isTrue,
          );
          expect(
            RecordCollectionView.occupiesFileName(
              'first.toml',
              loaded.records,
              loaded.diagnostics,
            ),
            isFalse,
          );
          expect(fresh.values, before.values);
          final saved = await recordService.updateRecord(fresh, {
            'name': 'After',
          });
          expect(saved.fileName, fresh.fileName);
          await expectRetired(
            recordService,
            fresh,
            observedName: 'work-job.toml',
          );
          expect(renamed.readAsStringSync(), contains('After'));
          await recordService.deleteRecord(saved);
          expect(oldFile.existsSync(), isFalse);
          expect(renamed.existsSync(), isFalse);
          await recordService.deleteRecord(loaded.records.last);
        },
      );

      test(
        'an embedded ID collision retires its handle, not its sibling',
        () async {
          final before = await recordService.createRecord(type, first, {
            'name': 'Before',
          });
          final sibling = await recordService.createRecord(type, second, {
            'name': 'Sibling',
          });
          final original = recordFile(first);
          final copy = original.copySync('${original.parent.path}/copy.toml');
          final bytes = copy.readAsBytesSync();
          await expectRetired(recordService, before);
          expect(original.readAsBytesSync(), bytes);
          expect(copy.readAsBytesSync(), bytes);
          await recordService.updateRecord(sibling, {'name': 'Independent'});

          final ambiguous = await recordService.loadRecords(collection);
          expect(ambiguous.records.single.id, second);
          expect(ambiguous.diagnostics.map((item) => item.fileName), [
            'copy.toml',
            'first.toml',
          ]);
          expect(ambiguous.diagnostics.map((item) => item.recordId), [
            first,
            first,
          ]);
          expect(
            RecordCollectionView.fileNamesClaimingId(
              first,
              ambiguous.records,
              ambiguous.diagnostics,
            ),
            ['copy.toml', 'first.toml'],
          );
          original.deleteSync();
          await expectRetired(recordService, before);
          final fresh = (await recordService.loadRecords(
            collection,
          )).records.first;
          expect(fresh.id, first);
          await recordService.deleteRecord(fresh);
          expect(copy.existsSync(), isFalse);
          expect(original.existsSync(), isFalse);
        },
      );

      test(
        'update snapshots input off UI and delete preserves unrelated content',
        () async {
          seed('unrelated = [1, 2] # scalar\n');
          final scalarBytes = file.readAsBytesSync();
          seedRecord(
            first,
            '# header\n${recordSource(first, 'name = "Before" # name\nenabled = true\ncount = 9\nmode = "brief"\nunknown = [1, 2] # unknown\n')}\n[future]\nflag = true\n',
          );
          seedRecord(second, recordSource(second, 'name = "Sibling"\n'));
          final siblingBytes = recordFile(second).readAsBytesSync();
          final before = (await recordService.loadRecords(
            collection,
          )).records.first;
          final desired = <String, Object?>{
            'name': 'After\nline',
            'enabled': false,
            'count': 0,
            'mode': 'detailed',
          };
          final updating = IOOverrides.runZoned(
            () => recordService.updateRecord(before, desired),
            createFile: (_) =>
                throw StateError('File access on the UI isolate.'),
            createDirectory: (_) =>
                throw StateError('Directory access on the UI isolate.'),
          );
          desired['name'] = 'Changed after admission';
          final saved = await updating;
          expect(saved.collection, collection);
          expect(saved.id, first);
          expect(saved.type, type);
          expect(saved.values, {
            'name': 'After\nline',
            'enabled': false,
            'count': 0,
            'mode': 'detailed',
          });
          expect(before.values['name'], 'Before');
          expect(() => saved.values.clear(), throwsUnsupportedError);
          final minimal = await recordService.updateRecord(saved, {'name': ''});
          expect(minimal.values, {'name': ''});
          final source = recordFile(first).readAsStringSync();
          expect(source, contains('# header'));
          expect(source, contains('unknown = [1, 2] # unknown'));
          expect(source, contains('[future]\nflag = true'));
          for (final optional in ['enabled', 'count', 'mode']) {
            expect(source, isNot(contains('$optional =')));
          }
          await IOOverrides.runZoned(
            () => recordService.deleteRecord(minimal),
            createFile: (_) =>
                throw StateError('File access on the UI isolate.'),
            createDirectory: (_) =>
                throw StateError('Directory access on the UI isolate.'),
          );
          expect(recordFile(first).existsSync(), isFalse);
          expect(recordFile(second).readAsBytesSync(), siblingBytes);
          expect(file.readAsBytesSync(), scalarBytes);
          expect(Directory(roots.localDataRoot).existsSync(), isFalse);
          expect(Directory(roots.cacheRoot).existsSync(), isFalse);
        },
      );

      test(
        'views reject another owner with the same catalog and roots',
        () async {
          final other = createOwner(records: records);
          final created = await recordService.createRecord(type, first, {
            'name': 'Created',
          });
          final changes = trackJobChanges(other);
          final loaded = (await other.loadRecords(collection)).records.single;
          await expectLater(
            other.updateRecord(created, {'name': 'Wrong owner'}),
            throwsArgumentError,
          );
          await expectLater(other.deleteRecord(created), throwsArgumentError);
          await expectLater(
            recordService.updateRecord(loaded, loaded.values),
            throwsArgumentError,
          );
          await expectLater(
            recordService.deleteRecord(loaded),
            throwsArgumentError,
          );
          expect(changes(), 0);
          // Rejection cannot retire either owner's usable baseline.
          await other.updateRecord(loaded, loaded.values);
          await recordService.deleteRecord(created);
          expect(recordFile(first).existsSync(), isFalse);
        },
      );

      for (final noOp in [false, true]) {
        test(
          'successful update (no-op: $noOp) retires only its old revision',
          () async {
            final before = await recordService.createRecord(type, first, {
              'name': 'Before',
            });
            final bytes = recordFile(first).readAsBytesSync();
            final modified = DateTime.utc(2001);
            recordFile(first).setLastModifiedSync(modified);
            final saved = await recordService.updateRecord(
              before,
              noOp ? before.values : {'name': 'Saved'},
            );
            expect(saved, isNot(same(before)));
            if (noOp) {
              expect(recordFile(first).readAsBytesSync(), bytes);
              expect(recordFile(first).lastModifiedSync().toUtc(), modified);
            }
            final changes = trackJobChanges(recordService);
            await expectRetired(recordService, before);
            expect(changes(), 0);
            final fresh = await recordService.updateRecord(saved, {
              'name': 'Fresh',
            });
            await expectRetired(recordService, saved);
            await recordService.deleteRecord(fresh);
            await expectRetired(recordService, fresh);
            final recreated = await recordService.createRecord(
              type,
              first,
              before.values,
            );
            // Even restoring the original bytes cannot revive a deleted revision.
            await expectRetired(recordService, before);
            await expectRetired(recordService, fresh);
            await recordService.deleteRecord(recreated);
          },
        );
      }

      for (final outcome in ['unchanged', 'missing', 'diagnostic', 'failed']) {
        test(
          'collection reload ($outcome) revokes only that collection',
          () async {
            final archive = RecordCollectionId('archive');
            final archiveType = RecordTypeId('${owner.value}.archived');
            final multi = createOwner(
              records: RecordCatalog([
                ...records.definitions,
                RecordTypeDefinition(
                  id: archiveType,
                  owner: PluginId(owner.value),
                  collection: archive,
                  collectionLabel: 'Archive',
                  label: 'Archived',
                  fields: records.definitions.single.fields,
                ),
              ]),
            );
            final original = recordSource(first, 'name = "Before"\n');
            seedRecord(first, original);
            final before = (await multi.loadRecords(collection)).records.single;
            // Same ID in another collection must have a separate revision/baseline.
            final other = await multi.createRecord(archiveType, first, {
              'name': 'Other',
            });
            final archiveFile = File(
              '${multi.collectionPath(archive)}/$first.toml',
            );
            final archiveBytes = archiveFile.readAsBytesSync();
            if (outcome == 'missing') recordFile(first).deleteSync();
            if (outcome == 'diagnostic') {
              recordFile(first).writeAsStringSync('invalid = [');
            }
            if (outcome == 'failed') {
              recordFile(first).parent.deleteSync(recursive: true);
              File(
                multi.collectionPath(collection),
              ).writeAsStringSync('obstruction');
            }
            RecordView? reloaded;
            if (outcome == 'failed') {
              await expectLater(
                multi.loadRecords(collection),
                throwsA(isA<FileSystemException>()),
              );
              File(multi.collectionPath(collection)).deleteSync();
            } else {
              final view = await multi.loadRecords(collection);
              if (outcome == 'unchanged') {
                reloaded = view.records.single;
              } else {
                expect(view.records, isEmpty);
                expect(
                  view.diagnostics,
                  outcome == 'diagnostic' ? hasLength(1) : isEmpty,
                );
              }
            }
            seedRecord(first, original);
            await expectRetired(multi, before);
            expect(archiveFile.readAsBytesSync(), archiveBytes);
            await multi.updateRecord(other, {'name': 'Still usable'});
            reloaded ??= (await multi.loadRecords(collection)).records.single;
            await multi.deleteRecord(reloaded);
            expect(recordFile(first).existsSync(), isFalse);
            expect(archiveFile.existsSync(), isTrue);
          },
        );
      }

      test(
        'records and scalar settings retain independent edit baselines',
        () async {
          final changes = trackJobChanges(recordService);
          seedRecord(first, recordSource(first, 'name = "First"\n'));
          seedRecord(second, recordSource(second, 'name = "Second"\n'));
          final loaded = await recordService.loadRecords(collection);
          final firstSaved = await recordService.updateRecord(
            loaded.records.first,
            {'name': 'Changed first'},
          );
          var scalar = await recordService.load();
          final secondSaved = await recordService.updateRecord(
            loaded.records.last,
            {'name': 'Changed second'},
          );
          scalar = await recordService.save(scalar, enabled, true);
          await recordService.deleteRecord(firstSaved);
          final fresh = await recordService.updateRecord(secondSaved, {
            'name': 'Fresh second',
          });
          await recordService.reset(scalar, enabled);
          await recordService.deleteRecord(fresh);
          expect(
            (await recordService.loadRecords(collection)).records,
            isEmpty,
          );
          // Only the three record updates and two deletes.
          expect(changes(), 5);
        },
      );

      for (final operation in ['update', 'noop', 'delete']) {
        test(
          'external $operation conflict retires the handle without retry',
          () async {
            final changes = trackJobChanges(recordService);
            final original = recordSource(first, 'name = "Before"\n');
            seedRecord(first, original);
            seedRecord(second, recordSource(second, 'name = "Independent"\n'));
            final loaded = await recordService.loadRecords(collection);
            final before = loaded.records.first;
            final external = '$original# external edit\n';
            recordFile(first).writeAsStringSync(external);
            await expectLater(
              operation == 'delete'
                  ? recordService.deleteRecord(before)
                  : recordService.updateRecord(
                      before,
                      operation == 'noop'
                          ? before.values
                          : {'name': 'Not published'},
                    ),
              throwsA(isA<ConfigurationConflictException>()),
            );
            expect(recordFile(first).readAsStringSync(), external);
            expect(before.values, {'name': 'Before'});
            recordFile(first).writeAsStringSync(original);
            await expectRetired(recordService, before);
            expect(changes(), 0);
            await recordService.updateRecord(loaded.records.last, {
              'name': 'Still usable',
            });
            final fresh = (await recordService.loadRecords(
              collection,
            )).records.first;
            await recordService.deleteRecord(fresh);
          },
        );
      }

      test(
        'external removal never recreates a record through update',
        () async {
          final original = recordSource(first, 'name = "Before"\n');
          seedRecord(first, original);
          final before = (await recordService.loadRecords(
            collection,
          )).records.single;
          recordFile(first).deleteSync();
          await expectLater(
            recordService.updateRecord(before, {'name': 'Not recreated'}),
            throwsA(isA<ConfigurationConflictException>()),
          );
          expect(recordFile(first).existsSync(), isFalse);
          seedRecord(first, original);
          await expectRetired(recordService, before);
          final fresh = (await recordService.loadRecords(
            collection,
          )).records.single;
          await recordService.deleteRecord(fresh);
        },
      );

      test(
        'duplicate creation conflict also retires the targeted baseline',
        () async {
          final before = await recordService.createRecord(type, first, {
            'name': 'Before',
          });
          final bytes = recordFile(first).readAsBytesSync();
          await expectLater(
            recordService.createRecord(type, first, {
              'name': 'Not overwritten',
            }),
            throwsA(isA<ConfigurationConflictException>()),
          );
          expect(recordFile(first).readAsBytesSync(), bytes);
          await expectRetired(recordService, before);
          final fresh = (await recordService.loadRecords(
            collection,
          )).records.single;
          await recordService.deleteRecord(fresh);
        },
      );

      test(
        'cross-owner winner is not merged or retried by the losing owner',
        () async {
          seedRecord(first, recordSource(first, 'name = "Before"\n'));
          final other = createOwner(records: records);
          final winner = (await recordService.loadRecords(
            collection,
          )).records.single;
          final loser = (await other.loadRecords(collection)).records.single;
          final winning = recordService.updateRecord(winner, {
            'name': 'Winner',
          });
          final losing = expectLater(
            other.updateRecord(loser, {'name': 'Loser', 'enabled': true}),
            throwsA(isA<ConfigurationConflictException>()),
          );
          final saved = await winning;
          await losing;
          final winnerBytes = recordFile(first).readAsBytesSync();
          await expectRetired(other, loser);
          expect(recordFile(first).readAsBytesSync(), winnerBytes);
          expect(saved.values, {'name': 'Winner'});
          await recordService.deleteRecord(saved);
          final recreated = await other.createRecord(type, first, {
            'name': 'Recreated',
          });
          await expectRetired(other, loser);
          await expectRetired(recordService, saved);
          await other.deleteRecord(recreated);
        },
      );

      test(
        'worker validation precedes I/O and preserves a usable handle',
        () async {
          final changes = trackJobChanges(recordService);
          seedRecord(first, recordSource(first, 'name = "Before"\n'));
          final before = (await recordService.loadRecords(
            collection,
          )).records.single;
          final original = recordFile(first).readAsBytesSync();
          final obstruction = File(roots.localStateRoot)
            ..writeAsStringSync('not a directory');
          for (final invalid in <Map<String, Object?>>[
            {},
            {'name': null},
            {'name': true},
            {'name': 'Name', 'enabled': 'true'},
            {'name': 'Name', 'count': -1},
            {'name': 'Name', 'mode': 'unknown'},
          ]) {
            await expectLater(
              recordService.updateRecord(before, invalid),
              throwsA(
                isA<InvalidRecordValue>()
                    .having(
                      (error) => error.collection,
                      'collection',
                      collection,
                    )
                    .having((error) => error.recordId, 'record ID', first),
              ),
            );
            expect(recordFile(first).readAsBytesSync(), original);
          }
          final unknown = {'name': 'Name', 'unknown': true};
          final unknownField = throwsA(
            isA<ConfigurationRecordFormatException>()
                .having((error) => error.collection, 'collection', collection)
                .having((error) => error.recordId, 'record ID', first)
                .having(
                  (error) => error.message,
                  'message',
                  'Cannot edit undeclared field "unknown".',
                ),
          );
          await expectLater(
            recordService.updateRecord(before, unknown),
            unknownField,
          );
          await expectLater(
            recordService.createRecord(type, first, unknown),
            unknownField,
          );
          expect(recordFile(first).readAsBytesSync(), original);
          expect(changes(), 0);
          obstruction.deleteSync();
          final saved = await recordService.updateRecord(before, {
            'name': 'Valid',
          });
          await recordService.deleteRecord(saved);
        },
      );

      for (final fieldCount in [1, 2]) {
        test(
          'R1 dotted $fieldCount-field structural validation preserves the handle',
          () async {
            final optional = RecordTypeId('${owner.value}.optional');
            final optionalService = createOwner(
              records: RecordCatalog([
                RecordTypeDefinition(
                  id: optional,
                  owner: PluginId(owner.value),
                  collection: collection,
                  collectionLabel: 'Jobs',
                  label: 'Optional',
                  fields: [
                    for (final field in ['a', 'b'].take(fieldCount))
                      RecordFieldDefinition(
                        id: RecordFieldId(field),
                        label: field,
                        type: const StringSettingType(),
                        required: false,
                      ),
                  ],
                ),
              ]),
            );
            seedRecord(
              first,
              'recordVersion = 2\nrecordId = "$first"\nrecordType = "$optional"\nvalues.a = "Before"\n',
            );
            final before = (await optionalService.loadRecords(
              collection,
            )).records.single;
            final original = recordFile(first).readAsBytesSync();
            await expectLater(
              optionalService.updateRecord(before, {}),
              throwsA(isA<InvalidRecordValue>()),
            );
            expect(recordFile(first).readAsBytesSync(), original);
            final saved = await optionalService.updateRecord(before, {
              'a': 'Valid',
            });
            expect(saved.values, {'a': 'Valid'});
            await optionalService.deleteRecord(saved);
          },
        );
      }

      for (final operation in ['update', 'delete', 'alias']) {
        test(
          '$operation failure conservatively retires only its baseline',
          () async {
            final changes = trackJobChanges(recordService);
            seedRecord(first, recordSource(first, 'name = "Before"\n'));
            seedRecord(second, recordSource(second, 'name = "Independent"\n'));
            final loaded = await recordService.loadRecords(collection);
            final before = loaded.records.first;
            final original = recordFile(first).readAsBytesSync();
            final obstruction = File(
              operation == 'alias'
                  ? '${recordFile(first).parent.path}/FIRST.toml'
                  : roots.localStateRoot,
            )..writeAsStringSync('obstruction');
            await expectLater(
              operation == 'delete'
                  ? recordService.deleteRecord(before)
                  : recordService.updateRecord(before, {
                      'name': 'Not confirmed',
                    }),
              operation == 'alias'
                  ? throwsA(isA<ConfigurationRecordFormatException>())
                  : throwsA(isA<FileSystemException>()),
            );
            expect(recordFile(first).readAsBytesSync(), original);
            obstruction.deleteSync();
            await expectRetired(recordService, before);
            expect(changes(), 0);
            await recordService.deleteRecord(loaded.records.last);
            final fresh = (await recordService.loadRecords(
              collection,
            )).records.single;
            await recordService.deleteRecord(fresh);
          },
        );
      }
    }, skip: !Platform.isLinux);

    test(
      'separate owners serialize record and scalar requests and preserve baselines',
      () async {
        final other = createOwner(records: records);
        final initial = await service.load();
        final stale = await other.load();
        final port = IsolateNameServer.lookupPortByName(workerName);
        final completions = <String>[];
        final creating = recordService
            .createRecord(type, first, {'name': 'First'})
            .then((value) {
              completions.add('create');
              return value;
            });
        final saving = service.save(initial, enabled, true).then((value) {
          completions.add('save');
          return value;
        });
        final listing = other.loadRecords(collection).then((value) {
          completions.add('list');
          return value;
        });
        expect((await creating).id, first);
        final saved = await saving;
        expectValue(saved, enabled, true, SettingValueSource.global);
        expect((await listing).records.single.id, first);
        expect(completions, ['create', 'save', 'list']);
        expect(IsolateNameServer.lookupPortByName(workerName), port);
        await expectLater(
          other.save(stale, limit, 8),
          throwsA(isA<ConfigurationConflictException>()),
        );
        await expectLater(service.loadRecords(collection), throwsArgumentError);
        expectValue(
          await service.reset(saved, enabled),
          enabled,
          false,
          SettingValueSource.defaultValue,
        );
        await recordService.close();
        final refreshed = await other.load();
        await other.loadRecords(collection);
        expect(
          (await other.createRecord(type, second, {'name': 'Second'})).id,
          second,
        );
        // Successful record reads/creates do not revoke a scalar edit baseline.
        expectValue(
          await other.save(refreshed, limit, 8),
          limit,
          8,
          SettingValueSource.global,
        );
        expect(IsolateNameServer.lookupPortByName(workerName), port);
      },
      skip: !Platform.isLinux,
    );

    test(
      'close fences and drains lock-blocked records plus another owner scalar save',
      () async {
        final peer = createOwner(records: records);
        final live = trackJobChanges(peer);
        final fenced = trackJobChanges(recordService);
        final initial = await service.load();
        final lock = File(
          '${roots.localStateRoot}/configuration/settings.lock',
        );
        lock.parent.createSync(recursive: true);
        final helper = File(
          'test/support/settings_lock.dart',
        ).copySync('${temporary.path}/settings_lock.dart');
        final process = await Process.start(
          '${Platform.environment['FLUTTER_ROOT']!}/bin/cache/dart-sdk/bin/dart',
          [helper.path, lock.path],
          workingDirectory: temporary.path,
        );
        addTearDown(() async {
          process.kill();
          await process.exitCode;
        });
        final stderr = process.stderr.transform(utf8.decoder).join();
        expect(
          await process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .first,
          'locked',
        );
        final creating = recordService.createRecord(type, first, {
          'name': 'Drained',
        });
        final saving = service.save(initial, enabled, true);
        final listing = recordService.loadRecords(collection);
        final recordClosing = recordService.close();
        expect(() => trackJobChanges(recordService), throwsStateError);
        final scalarClosing = service.close();
        expect(recordService.close(), same(recordClosing));
        var closed = false;
        final closing = Future.wait([
          recordClosing,
          scalarClosing,
        ]).then((_) => closed = true);
        await expectLater(
          recordService.loadRecords(collection),
          throwsStateError,
        );
        await expectLater(
          recordService.createRecord(type, second, {'name': 'Late'}),
          throwsStateError,
        );
        await expectLater(recordService.load(), throwsStateError);
        await expectLater(service.save(initial, limit, 8), throwsStateError);
        // The existing process-lock fixture gates real native I/O, not a fake store.
        await Future<void>.delayed(Duration.zero);
        expect(closed, isFalse);
        expect(file.existsSync(), isFalse);
        expect(recordFile(first).existsSync(), isFalse);
        expect((live(), fenced()), (0, 0));
        expect(IsolateNameServer.lookupPortByName(workerName), isNotNull);
        process.stdin.writeln('release');
        await process.stdin.flush();
        expect(await process.exitCode, 0, reason: await stderr);
        expect((await creating).values, {'name': 'Drained'});
        expectValue(await saving, enabled, true, SettingValueSource.global);
        expect((await listing).records.single.id, first);
        await closing;
        expect((live(), fenced()), (1, 0));
        await peer.close();
        expect(closed, isTrue);
        expect(IsolateNameServer.lookupPortByName(workerName), isNull);
        expect(recordFile(second).existsSync(), isFalse);
        final successor = createOwner(records: records);
        final fresh = trackJobChanges(successor);
        final saved = (await successor.loadRecords(collection)).records.single;
        expect(saved.id, first);
        expect(fresh(), 0);
        await successor.deleteRecord(saved);
        expect((live(), fenced(), fresh()), (1, 0, 1));
        expectValue(
          await successor.load(),
          enabled,
          true,
          SettingValueSource.global,
        );
      },
      skip: !Platform.isLinux,
    );

    for (final deleting in [false, true]) {
      test(
        'close drains a lock-blocked ${deleting ? 'delete' : 'update'} and serial scalar/record work',
        () async {
          seedRecord(first, recordSource(first, 'name = "Before"\n'));
          seedRecord(second, recordSource(second, 'name = "Second"\n'));
          final loaded = await recordService.loadRecords(collection);
          final initial = await service.load();
          final original = recordFile(first).readAsBytesSync();
          final lock = File(
            '${roots.localStateRoot}/configuration/settings.lock',
          );
          lock.parent.createSync(recursive: true);
          final helper = File(
            'test/support/settings_lock.dart',
          ).copySync('${temporary.path}/settings_lock.dart');
          final process = await Process.start(
            '${Platform.environment['FLUTTER_ROOT']!}/bin/cache/dart-sdk/bin/dart',
            [helper.path, lock.path],
            workingDirectory: temporary.path,
          );
          addTearDown(() async {
            process.kill();
            await process.exitCode;
          });
          final stderr = process.stderr.transform(utf8.decoder).join();
          expect(
            await process.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter())
                .first,
            'locked',
          );
          final completions = <String>[];
          final mutation =
              (deleting
                      ? recordService
                            .deleteRecord(loaded.records.first)
                            .then((_) => null)
                      : recordService.updateRecord(loaded.records.first, {
                          'name': 'Drained',
                        }))
                  .then((value) {
                    completions.add('mutation');
                    return value;
                  });
          final saving = service.save(initial, enabled, true).then((value) {
            completions.add('scalar');
            return value;
          });
          final removing = recordService.deleteRecord(loaded.records.last).then(
            (_) {
              completions.add('delete-second');
            },
          );
          final listing = recordService.loadRecords(collection).then((value) {
            completions.add('list');
            return value;
          });
          final recordClosing = recordService.close();
          final scalarClosing = service.close();
          expect(recordService.close(), same(recordClosing));
          var closed = false;
          final closing = Future.wait([
            recordClosing,
            scalarClosing,
          ]).then((_) => closed = true);
          await expectLater(
            recordService.updateRecord(loaded.records.first, {'name': 'Late'}),
            throwsStateError,
          );
          await expectLater(
            recordService.deleteRecord(loaded.records.last),
            throwsStateError,
          );
          await expectLater(
            recordService.loadRecords(collection),
            throwsStateError,
          );
          await expectLater(service.save(initial, limit, 8), throwsStateError);
          // Pipe-gated native lock ownership, not a timing threshold, prevents
          // any of these admitted writes from completing before release.
          await Future<void>.delayed(Duration.zero);
          expect(completions, isEmpty);
          expect(closed, isFalse);
          expect(recordFile(first).readAsBytesSync(), original);
          expect(recordFile(second).existsSync(), isTrue);
          expect(file.existsSync(), isFalse);
          expect(IsolateNameServer.lookupPortByName(workerName), isNotNull);
          process.stdin.writeln('release');
          await process.stdin.flush();
          expect(await process.exitCode, 0, reason: await stderr);
          final changed = await mutation;
          if (deleting) {
            expect(changed, isNull);
          } else {
            expect(changed!.values, {'name': 'Drained'});
          }
          expectValue(await saving, enabled, true, SettingValueSource.global);
          await removing;
          final listed = await listing;
          expect(listed.records, deleting ? isEmpty : hasLength(1));
          expect(completions, ['mutation', 'scalar', 'delete-second', 'list']);
          await closing;
          expect(closed, isTrue);
          expect(IsolateNameServer.lookupPortByName(workerName), isNull);
          expect(recordFile(first).existsSync(), !deleting);
          expect(recordFile(second).existsSync(), isFalse);
          final successor = createOwner(records: records);
          final fresh = await successor.loadRecords(collection);
          if (deleting) {
            expect(fresh.records, isEmpty);
          } else {
            expect(fresh.records.single.values, {'name': 'Drained'});
          }
        },
        skip: !Platform.isLinux,
      );
    }
  });

  test(
    'prepared snapshots reuse exact declarations and captured service values without discovery',
    () async {
      final installation = Directory('${temporary.path}/installed/probe')
        ..createSync(recursive: true);
      File('${installation.path}/settings.schema.json').writeAsStringSync(
        jsonEncode({
          'schemaVersion': 1,
          'definitions': [
            {
              'id': enabled.value,
              'type': 'boolean',
              'default': false,
              'label': 'Enabled',
              'category': 'General',
              'section': 'Display',
            },
          ],
        }),
      );
      File(
        '${installation.path}/adele_plugin.installation.json',
      ).writeAsStringSync(
        jsonEncode({
          'manifestVersion': 1,
          'metadata': {
            'id': owner.value,
            'version': '1',
            'displayName': 'Probe',
          },
          'settingsSchema': 'settings.schema.json',
          'components': <String, Object?>{},
        }),
      );
      final prepared = await PreparedPluginCatalog.discover(
        installation.parent.path,
      );
      expect(prepared.issues, isEmpty);
      final original = prepared.installations.single;
      final settings = createOwner(
        settings: applicationSettingsCatalog(prepared),
      );
      final view = await settings.load();
      installation.deleteSync(recursive: true);
      final captured = PreparedSettingsSnapshot.fromResolution(
        prepared,
        view.catalog,
        values: view.values,
        failures: view.failures,
      );
      expect(captured.read(original, enabled.value).value, false);
      final unrelated = await service.load();
      expect(
        () => PreparedSettingsSnapshot.fromResolution(
          prepared,
          unrelated.catalog,
          values: unrelated.values,
          failures: unrelated.failures,
        ),
        throwsArgumentError,
      );
      final failure = StateError('failed startup load');
      final failed = PreparedSettingsSnapshot.fromFailure(prepared, failure);
      expect(
        () => failed.validateInstallation(original),
        throwsA(same(failure)),
      );
      if (Platform.isLinux) {
        await settings.save(view, enabled, true);
        expect(captured.read(original, enabled.value).value, false);
        final updated = await settings.load();
        expect(
          PreparedSettingsSnapshot.fromResolution(
            prepared,
            updated.catalog,
            values: updated.values,
            failures: updated.failures,
          ).read(original, enabled.value).value,
          true,
        );
      }
    },
  );
}

Future<bool> _rejectChildOwner(
  SettingsCatalog catalog,
  PlatformStorageRoots roots,
) => Isolate.run(() {
  try {
    GlobalSettingsService(catalog: catalog, roots: roots);
    return false;
  } on StateError {
    return true;
  }
});
