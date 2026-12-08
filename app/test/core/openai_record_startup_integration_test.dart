@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/backend_credential_host.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/record_apply_coordinator.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_desktop/ui/settings/record_credential_controls.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../../../tools/backend_artifacts.dart';
import '../support/openai_provider_fixture.dart';

void main() {
  final repository = Directory.current.parent;
  final prepared = PreparedOpenaiProvider(repository);
  late File observerArtifact;
  setUpAll(() async {
    await prepared.prepare();
    observerArtifact = await prepared.compileBackend(
      'app/test/fixtures/backend_credential_consumer.dart',
      'observer.aot',
    );
  });

  prepared.applicationScenario(
    'Global Settings retries a failed AOT capture without re-saving the record or its draft',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final connection = fixture.connection;
      final old = fixture.capture('work');
      final personal = fixture.capture('personal');
      final file = fixture.workFile;
      final endpoint = '${fixture.origin}/retry/responses';
      await ui.expand(id);
      await ui.update(id, 'Saved work', endpoint);
      final gate = gates.single;
      await gate.entered.future.timeout(const Duration(seconds: 10));
      final saved = file.readAsBytesSync();
      expect(utf8.decode(saved), contains(endpoint));
      // The write was acknowledged. Only now make the next real enumeration
      // ambiguous; neither the record nor its protected association changes.
      final alias = File('${fixture.roots.configurationRoot}/providers.')
        ..createSync(exclusive: true);
      try {
        gate.release();
        await ui.status(id, 'Not applied');
      } finally {
        alias.deleteSync();
      }
      expect(find.text('Saved configuration'), findsOneWidget);
      old.expectSame(fixture.capture('work'));
      personal.expectSame(fixture.capture('personal'));
      expect(file.readAsBytesSync(), saved);
      await ui.press('record-edit-providers-$id');
      final field = 'record-input-providers-$id-display-name';
      final editor = ui.tester.widget<TextField>(ui.key(field)).controller!;
      expect(editor.text, 'Saved work');
      await ui.enter(field, 'Unsaved work');
      final slot = find.descendant(
        of: ui.key('record-providers-$id'),
        matching: find.byType(RecordCredentialControls),
      );
      final savedHandle = ui.tester
          .widget<RecordCredentialControls>(slot)
          .record;
      await ui.press('record-apply-retry-providers-$openaiRecordType-$id');
      await ui.status(id, 'Applied');
      expect(file.readAsBytesSync(), saved);
      expect(
        ui.tester.widget<TextField>(ui.key(field)).controller,
        same(editor),
      );
      expect(editor.text, 'Unsaved work');
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
      expect(fixture.connection, same(connection));
      final fresh = fixture.capture('work');
      old.expectReplacement(fresh);
      await old.expectRetired(fixture);
      expect(fresh.inference.provider.displayName, 'Saved work');
      expect(fresh.catalog.provider.displayName, 'Saved work');
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      personal.expectSame(fixture.capture('personal'));
      // Even a repeated no-op update would retire the UI's worker revision.
      // Checking this slot uses that same acknowledged revision, without Reload.
      expect(
        ui.tester.widget<RecordCredentialControls>(slot).record,
        same(savedHandle),
      );
      await ui.credential('check', id);
      expect(find.text('Credential stored locally'), findsOneWidget);
      await fixture.expectRoutes(
        fresh,
        'retry',
        'test-work-key',
        fixture.reference('work'),
      );
    },
    heldCaptures: 1,
    holdBeforeScan: true,
  );

  prepared.applicationScenario(
    'Global Settings orders overlapping saves and applies the '
    'latest endpoint even after the Settings route is gone',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final original = fixture.capture('work');
      final personal = fixture.capture('personal');
      await ui.expand(id);
      await ui.update(id, 'First edit', '${fixture.origin}/first/responses');
      await gates[0].entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      await ui.update(id, 'Latest edit', '${fixture.origin}/latest/responses');
      expect(
        fixture.workFile.readAsStringSync(),
        contains('/latest/responses'),
      );
      original.expectSame(fixture.capture('work'));
      gates[0].release();
      // The backend serialized the calls: the first response has now returned,
      // but it must not mark the second acknowledged edit Applied.
      await gates[1].entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      final first = fixture.capture('work');
      original.expectReplacement(first);
      expect(first.inference.provider.displayName, 'First edit');
      await ui.dismiss();
      final published = fixture.registry.changes.firstWhere(
        (_) => fixture.registry
            .providersFor(modelProviderCapability)
            .any((p) => p.displayName == 'Latest edit'),
      );
      gates[1].release();
      await published.timeout(const Duration(seconds: 10));
      expect(find.byType(GlobalSettingsDialog), findsNothing);
      final latest = fixture.capture('work');
      first.expectReplacement(latest);
      await first.expectRetired(fixture);
      personal.expectSame(fixture.capture('personal'));
      await fixture.expectRoutes(
        latest,
        'latest',
        'test-work-key',
        fixture.reference('work'),
      );
      await ui.open();
      await ui.status(id, 'Applied');
    },
    heldCaptures: 2,
  );

  prepared.applicationScenario(
    'accepted application exit fences a Global Settings apply with a real '
    'worker capture still pending on its AOT connection',
    (ui, fixture, gates) async {
      const id = 'work-openai';
      final application = ui.tester
          .widget<GlobalSettingsDialog>(find.byType(GlobalSettingsDialog))
          .recordApplication!()!;
      final key = (
        collection: RecordCollectionId('providers'),
        type: RecordTypeId(openaiRecordType),
        id: ConfigurationRecordId(id),
      );
      await ui.expand(id);
      await ui.update(
        id,
        'Saved before exit',
        '${fixture.origin}/exit/responses',
      );
      final gate = gates.single;
      await gate.entered.future.timeout(const Duration(seconds: 10));
      await ui.status(id, 'Applying...');
      final exiting = ui.tester.binding.handleRequestAppExit();
      await ui.until(
        () => application.outcome(key)?.status == RecordApplyStatus.unavailable,
        'exit fencing pending application',
      );
      gate.release();
      expect(await exiting, AppExitResponse.exit);
      expect(fixture.bootstrap.state, ApplicationPluginState.closed);
      expect(gate.returned.isCompleted, isTrue);
      expect(application.outcome(key)?.status, RecordApplyStatus.unavailable);
      expect(fixture.workFile.readAsStringSync(), contains('/exit/responses'));
      expect(fixture.requests, isEmpty);
    },
    heldCaptures: 1,
  );

  test(
    'stock SIWC-only startup publishes one pair without authentication',
    () async {
      final fixture = await prepared.prepareFixture();
      for (final record in fixture.records.values) {
        final detached = await fixture.associations.forget(
          record,
          RecordCredentialSlotId('api-key'),
        );
        await fixture.settings.deleteRecord(detached.record);
      }
      const id = 'subscription-chat';
      await fixture.settings.createRecord(
        RecordTypeId(openaiSiwcType),
        ConfigurationRecordId(id),
        {'display-name': 'Subscription Chat'},
      );
      expect(fixture.storage.values, isEmpty);
      fixture.storage.clearCalls();
      await fixture.start();
      final chat = fixture.captureSiwc(id);
      expect(
        fixture.connection.capabilityExposures.map((e) => e.providerId),
        unorderedEquals([
          '$openaiSiwcType.$id',
          '$openaiSiwcType.model-catalog.$id',
        ]),
      );
      expect(chat.inference.provider.displayName, 'Subscription Chat');
      expect(chat.catalog.provider.displayName, 'Subscription Chat');
      expect(fixture.localStateLookups, 0);
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
    },
  );

  test('stock SIWC startup shares one quota-counted managed capture', () async {
    final fixture = await prepared.prepareFixture();
    final ids = List.generate(
      BackendCredentialHost.maxCaptures,
      (i) => 'chat-$i',
    );
    for (final id in ids) {
      await fixture.settings.createRecord(
        RecordTypeId(openaiSiwcType),
        ConfigurationRecordId(id),
        {'display-name': id},
      );
    }
    await fixture.start();
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    final work = fixture.capture('work');
    final contexts = configuredContexts(fixture.connection).values.toSet();
    final originals = {for (final id in ids) id: fixture.captureSiwc(id)};
    for (final entry in originals.entries) {
      final exposures = fixture.connection.capabilityExposures.where(
        (e) =>
            e.providerId == entry.value.inference.provider.id.value ||
            e.providerId == entry.value.catalog.provider.id.value,
      );
      expect(exposures, hasLength(2));
      final context = exposures
          .map((e) => e.configurationContext)
          .toSet()
          .single;
      expect(context, matches(RegExp(r'^dynamic:[0-9]+$')));
      expect(contexts.add(context), true);
    }
    // Each targeted publication keeps its own genuine capture. The siblings
    // still on the startup observation cost exactly one, not zero or N.
    for (final id in ids.take(ids.length - 1)) {
      expect(
        await fixture.refresh(id, openaiSiwcType),
        refreshResult('applied', 'replaced'),
      );
      originals[id]!.expectReplacement(fixture.captureSiwc(id));
    }
    final last = ids.last;
    expect(
      await fixture.refresh(last, openaiSiwcType),
      refreshResult('failed', 'credential_capture_capture_capacity'),
    );
    originals[last]!.expectSame(fixture.captureSiwc(last));
    expect(fixture.localStateLookups, 0);
    expect(
      File(
        '${fixture.roots.localStateRoot}/plugins/openai/siwc/host-id',
      ).existsSync(),
      false,
    );
    expect(fixture.storage.calls, isEmpty);
    // This terminal, unassociated selection releases its last startup lease.
    // A later explicit apply can use the returned capacity on the same host.
    final events = await originals[last]!.inferenceClient
        .invoke(providerRequest('fixture-model'))
        .toList();
    expect(events.single.terminal!.failure!.providerCode, 'siwc_notConfigured');
    expect(
      await fixture.refresh(last, openaiSiwcType),
      refreshResult('applied', 'replaced'),
    );
    expect(fixture.storage.calls, isEmpty);
    expect(fixture.requests, isEmpty);
    work.expectSame(fixture.capture('work'));
    await fixture.expectRoutes(
      work,
      'work',
      'test-work-key',
      fixture.reference('work'),
    );
  });

  test(
    'stock SIWC reconstructs only its durable session across apply and restart',
    () async {
      final fixture = await prepared.prepareFixture();
      final peer = await ManagedSiwcPeer.start(newRegistrations: 2);
      addTearDown(peer.close);
      final setup = await prepared.compileBackend(
        'plugins/openai/packages/backend/test/fixtures/managed_siwc_backend.dart',
        'setup.aot',
      );
      final stock = await prepared.compileBackend(
        'app/test/core/fixtures/openai_siwc_loopback.dart',
        'stock-loopback.aot',
      );
      final executable = '${fixture.installationRoot}/openai/backend.aot';
      const active = 'active-chat',
          pending = 'interrupted-chat',
          missing = 'missing-chat';
      const ids = [active, pending, missing];
      for (final id in ids) {
        await fixture.settings.createRecord(
          RecordTypeId(openaiSiwcType),
          ConfigurationRecordId(id),
          {'display-name': id},
        );
      }

      // Only the setup artifact has test-only sign-in controls. Kill it during
      // a real rotating exchange, leaving a genuine interrupted reservation.
      await setup.copy(executable);
      await fixture.start();
      final seed = fixture.connection;
      Future<void> setupCall(
        String method,
        Map<String, Object?> payload,
      ) async => expect(await seed.request(method, payload), {
        'result': 'done',
      }, reason: method);
      final minute = DateTime.now()
          .toUtc()
          .difference(DateTime.utc(2026, 12))
          .inMinutes;
      peer.minute = minute;
      await setupCall('clock', {'minute': minute});
      await setupCall('open', {'port': peer.port, 'records': <String>[]});
      for (final id in ids) {
        await setupCall('attach', {'record': id});
        if (id != missing) await setupCall('authorize', {'record': id});
      }
      await setupCall('open', {
        'port': peer.port,
        'records': [pending],
      });
      await setupCall('clock', {'minute': minute + 60});
      peer.holdRefresh();
      final interrupted = seed
          .request('infer', {'record': pending})
          .then<void>((_) {}, onError: (Object _) {});
      await Future.any([
        peer.refreshEntered!.future,
        interrupted.then<void>((_) => fail('Renewal was not admitted.')),
      ]);
      await fixture.bootstrap.close();
      peer.releaseRefresh();
      await interrupted;
      final references = <String, CredentialReference>{};
      for (final id in ids) {
        final source = fixture.providerFile('$id.toml').readAsStringSync();
        references[id] = fixture.storage.values.keys.singleWhere(
          (r) => source.contains(r.value),
        );
      }
      expect(references.values.toSet(), hasLength(ids.length));
      expect(fixture.storage.values.remove(references[missing]) != null, true);
      final durable = Map.of(fixture.storage.values);
      final requestsAfterSeed = peer.requests;
      final lookupsAfterSeed = fixture.localStateLookups;
      void expectDurable() {
        // Compare without rendering any protected envelope in test failures.
        expect(fixture.storage.values.length, durable.length);
        expect(
          durable.entries.every(
            (e) => fixture.storage.values[e.key] == e.value,
          ),
          true,
        );
        expect(peer.browserCalls, 2);
        expect(peer.refreshCalls, 1);
        expect(peer.revocations, isEmpty);
        expect(peer.badRequests, 0);
      }

      // Same installation, records and protected storage. The controller dies
      // with its host. No authority or in-memory authentication crosses this gap.
      await stock.copy(executable);
      fixture.startupArguments[openaiId] = [
        '${peer.port}',
        '${fixture.server.port}',
      ];
      fixture.storage.clearCalls();
      await fixture.start();
      final connection = fixture.connection;
      final api = fixture.capture('work');
      final old = fixture.captureSiwc(active);
      final interruptedBinding = fixture.captureSiwc(pending);
      final missingBinding = fixture.captureSiwc(missing);
      expect(connection.capabilityExposures, hasLength(2 * (2 + ids.length)));
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      old.inferenceClient.invoke(
        providerRequest('fixture-model'),
      ); // Unlistened.
      expect(fixture.localStateLookups, lookupsAfterSeed);
      expect(fixture.storage.calls, isEmpty);
      expect(peer.requests, requestsAfterSeed);
      expect(fixture.requests, isEmpty);
      expectDurable();

      Future<void> consume(ConfiguredBinding binding) async {
        fixture.storage.clearCalls();
        final lists = peer.models.length, calls = peer.responses.length;
        final apiRequests = fixture.requests.length;
        final model =
            (await binding.catalogClient.listModels()).models.single.modelId;
        expect(model, 'fixture-model');
        final events = await binding.inferenceClient
            .invoke(providerRequest(model))
            .toList();
        final terminal = events.last.terminal!;
        expect(
          terminal.settlement,
          ModelProviderSettlement.completed,
          reason: terminal.failure?.providerCode,
        );
        expect(
          events
              .where((e) => e.kind == ModelProviderEventKind.output)
              .single
              .output!
              .text,
          'Hello.',
        );
        expect(peer.models.skip(lists), [1]);
        expect(peer.responses.skip(calls), [1]);
        expect(fixture.storage.readReferences.toSet(), {references[active]});
        expect(fixture.requests, hasLength(apiRequests));
      }

      await consume(old);
      expect(fixture.localStateLookups, lookupsAfterSeed + 1);
      final requestsAfterUse = peer.requests;
      for (final (id, binding, code) in [
        (pending, interruptedBinding, 'recoveryRequired'),
        (missing, missingBinding, 'missingLocally'),
      ]) {
        fixture.storage.clearCalls();
        final failed = await binding.inferenceClient
            .invoke(providerRequest('fixture-model'))
            .toList();
        expect(failed.single.terminal!.failure!.providerCode, 'siwc_$code');
        await expectLater(
          binding.catalogClient.listModels(),
          throwsA(
            isA<ModelCatalogFailure>().having(
              (e) => e.code,
              'code',
              'unavailable',
            ),
          ),
        );
        expect(fixture.storage.readReferences.toSet(), {references[id]});
      }
      expect(peer.requests, requestsAfterUse);
      expect(fixture.requests, isEmpty);
      expectDurable();

      // Both controls are declared but only one kind may replace this pair.
      expect(
        await fixture.refresh(active),
        refreshResult('failed', 'record_type_mismatch'),
      );
      expect(
        await fixture.refresh('work-openai', openaiSiwcType),
        refreshResult('failed', 'record_type_mismatch'),
      );
      api.expectSame(fixture.capture('work'));
      old.expectSame(fixture.captureSiwc(active));
      final records = (await fixture.settings.loadRecords(
        RecordCollectionId('providers'),
      )).records;
      RecordView saved(String id) =>
          records.singleWhere((e) => e.id.value == id);
      await fixture.settings.updateRecord(saved(active), {
        'display-name': 'Renamed Chat',
      });
      final lookups = fixture.localStateLookups;
      expect(
        await fixture.refresh(active, openaiSiwcType),
        refreshResult('applied', 'replaced'),
      );
      final fresh = fixture.captureSiwc(active);
      old.expectReplacement(fresh);
      expect(fresh.inference.provider.displayName, 'Renamed Chat');
      expect(fresh.catalog.provider.displayName, 'Renamed Chat');
      await old.expectRetired(fixture);
      api.expectSame(fixture.capture('work'));
      interruptedBinding.expectSame(fixture.captureSiwc(pending));
      missingBinding.expectSame(fixture.captureSiwc(missing));
      expect(fixture.localStateLookups, lookups);
      expect(peer.requests, requestsAfterUse);
      await consume(fresh);
      expectDurable();

      // An unrelated API-key apply cannot retire the authenticated SIWC pair,
      // switch its account, or require a new browser authorization.
      final apiRequestsOnly = peer.requests;
      await fixture.expectRoutes(
        api,
        'work',
        'test-work-key',
        fixture.reference('work'),
      );
      final work = saved('work-openai');
      await fixture.settings.updateRecord(work, {
        ...work.values,
        'display-name': 'Renamed Work',
      });
      expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
      final freshApi = fixture.capture('work');
      api.expectReplacement(freshApi);
      await api.expectRetired(fixture);
      expect(freshApi.inference.provider.displayName, 'Renamed Work');
      expect(freshApi.catalog.provider.displayName, 'Renamed Work');
      fresh.expectSame(fixture.captureSiwc(active));
      await fixture.expectRoutes(
        freshApi,
        'work',
        'test-work-key',
        fixture.reference('work'),
      );
      expect(peer.requests, apiRequestsOnly);
      await consume(fresh);
      expectDurable();

      await fixture.settings.updateRecord(saved('personal-openai'), {
        'display-name': 'Invalid Personal',
        'endpoint': 'http://public.example.invalid/private',
      });
      final beforeRestart = peer.requests;
      final apiRequestsBeforeRestart = fixture.requests.length;
      final lookupsBeforeRestart = fixture.localStateLookups;
      await fixture.restart();
      expect(connection.isClosed, true);
      final reconstructed = fixture.captureSiwc(active);
      fresh.expectReplacement(reconstructed);
      expect(fixture.storage.calls, isEmpty);
      expect(peer.requests, beforeRestart);
      expect(fixture.requests, hasLength(apiRequestsBeforeRestart));
      expect(fixture.localStateLookups, lookupsBeforeRestart);
      expect(
        fixture.connection.capabilityExposures.map((e) => e.providerId),
        unorderedEquals([
          '$openaiRecordType.work-openai',
          '$openaiCatalogId.work-openai',
          for (final id in ids) ...[
            '$openaiSiwcType.$id',
            '$openaiSiwcType.model-catalog.$id',
          ],
        ]),
      );
      await fixture.expectRoutes(
        fixture.capture('work'),
        'work',
        'test-work-key',
        fixture.reference('work'),
      );
      await consume(reconstructed);
      final vaultCalls = List.of(fixture.storage.calls);
      final requests = peer.requests;
      await fixture.bootstrap.close();
      expect(fixture.storage.calls, vaultCalls);
      expect(peer.requests, requests);
      expectDurable();
    },
  );

  for (final chatGptConfigured in [false, true]) {
    test('stock OpenAI AOT advertises configured pairs without credential access '
        '(ChatGPT configured: $chatGptConfigured)', () async {
      final temporary = await Directory.systemTemp.createTemp(
        'adele-openai-record-startup-',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final roots = PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${temporary.path}/config',
        localStateRoot: '${temporary.path}/state',
        localDataRoot: '${temporary.path}/data',
        cacheRoot: '${temporary.path}/cache',
      );
      final installationRoot = Directory('${temporary.path}/installations');
      final installationDirectory = await Directory(
        '${installationRoot.path}/openai',
      ).create(recursive: true);
      await prepared.openai.copy('${installationDirectory.path}/backend.aot');
      await publishStockPluginInstallation(
        repositoryRoot: repository,
        installationDirectory: installationDirectory,
        pluginId: openaiId,
        displayName: 'OpenAI',
        backend: true,
      );
      final catalog = await PreparedPluginCatalog.discover(
        installationRoot.path,
      );
      expect(catalog.issues, isEmpty);
      final installation = catalog.installations.single;
      expect(installation.backendConsumedRecordTypes, [
        RecordTypeId(openaiRecordType),
        RecordTypeId(openaiSiwcType),
      ]);
      expect(installation.backendConsumedCredentialSlotsToJson(), [
        {
          'recordType': openaiRecordType,
          'slots': ['api-key'],
        },
      ]);
      final definition = catalog.records.definition(
        RecordTypeId(openaiRecordType),
      );
      expect(definition.owner, PluginId(openaiId));
      expect(definition.fields.map((field) => field.id.value), [
        'display-name',
        'endpoint',
      ]);
      final slot = definition.credentialSlots.single.id;
      expect(slot, RecordCredentialSlotId('api-key'));

      final settings = GlobalSettingsService(
        catalog: catalog.settings,
        records: catalog.records,
        roots: roots,
      );
      addTearDown(settings.close);
      final storage = ProviderStorage();
      final credentials = CredentialService(storage);
      addTearDown(credentials.close);
      final associations = RecordCredentialService(
        settings: settings,
        credentials: credentials,
      );
      addTearDown(associations.close);
      expect(storage.calls, isEmpty);
      final records = <String, RecordView>{};
      for (final id in ['work', 'personal']) {
        final record = await settings
            .createRecord(definition.id, ConfigurationRecordId('$id-openai'), {
              'display-name': id == 'work' ? 'Work' : 'Personal',
              if (id == 'work') 'endpoint': 'https://work.example.invalid/v1',
            });
        final attached = await associations.attach(
          record,
          slot,
          CredentialSecret('test-only-$id-api-key'),
        );
        expect(attached.status, RecordCredentialStatus.stored);
        records[id] = attached.record;
      }
      expect(storage.values, hasLength(2));
      const chatId = 'subscription-chat';
      const chatInference = '$openaiSiwcType.$chatId';
      const chatCatalog = '$openaiSiwcType.model-catalog.$chatId';
      if (chatGptConfigured) {
        await settings.createRecord(
          RecordTypeId(openaiSiwcType),
          ConfigurationRecordId(chatId),
          {'display-name': 'Subscription Chat'},
        );
      }
      File accountFile(String stem) =>
          File('${settings.collectionPath(definition.collection)}/$stem.toml');
      final personalFile = accountFile('personal');
      final personalBytes = await personalFile.readAsBytes();
      records['work'] = await settings.updateRecord(records['work']!, {
        ...records['work']!.values,
        'display-name': 'Work Renamed',
      });
      expect(records['work']!.id, ConfigurationRecordId('work-openai'));
      expect(await personalFile.readAsBytes(), personalBytes);
      final persisted = <String, String>{};
      for (final id in ['work', 'personal']) {
        persisted[id] = await accountFile(id).readAsString();
        expect(persisted[id], contains('recordId = "$id-openai"'));
        expect(persisted[id], contains('[credentials]'));
        expect(persisted[id], isNot(contains('test-only-')));
      }
      for (final reference in storage.values.keys) {
        expect(
          persisted.values.where((text) => text.contains(reference.value)),
          hasLength(1),
        );
      }

      // Explicit association writes above may verify the keyring. Projection and
      // backend startup must not read it; only controlled requests below may do so.
      storage.calls.clear();
      final projected = await settings.loadStartupRecords(
        catalog,
        installation,
      );
      final expectedRecords = <Map<String, Object?>>[
        if (chatGptConfigured)
          {
            'collection': 'providers',
            'type': openaiSiwcType,
            'id': chatId,
            'values': {'display-name': 'Subscription Chat'},
          },
        {
          'collection': 'providers',
          'type': openaiRecordType,
          'id': 'personal-openai',
          'values': {'display-name': 'Personal'},
        },
        {
          'collection': 'providers',
          'type': openaiRecordType,
          'id': 'work-openai',
          'values': {
            'display-name': 'Work Renamed',
            'endpoint': 'https://work.example.invalid/v1',
          },
        },
      ];
      expect(projected.diagnostics, isEmpty);
      expect(projected.records, unorderedEquals(expectedRecords));
      final serialized = jsonEncode(projected.records);
      for (final forbidden in [
        'credentials',
        'cred_',
        'test-only-',
        roots.configurationRoot,
        'revision',
      ]) {
        expect(serialized, isNot(contains(forbidden)));
      }
      expect(storage.calls, isEmpty);

      final registry = CapabilityRegistry();
      final extensions = ExtensionRegistry();
      var loads = 0;
      late StartupRecordsView startupRecords;
      GlobalSettingsService? reader;
      RecordCredentialService? backendAssociations;
      final bootstrap = ApplicationPluginBootstrap(
        registry,
        extensions,
        loadSettings: (prepared) async =>
            PreparedSettingsSnapshot.resolve(prepared),
        loadRecords: (prepared, owner) async {
          loads++;
          reader = GlobalSettingsService(
            catalog: prepared.settings,
            records: prepared.records,
            roots: roots,
          );
          backendAssociations = RecordCredentialService(
            settings: reader!,
            credentials: credentials,
          );
          return startupRecords = await reader!.loadStartupRecords(
            prepared,
            owner,
          );
        },
        credentialAssociations: () => backendAssociations!,
      );
      addTearDown(() async {
        await bootstrap.close();
        await backendAssociations?.close();
        await reader?.close();
      });
      await bootstrap.start(
        installationRoot: installationRoot.path,
        dartaotruntimeExecutable: prepared.runtime,
        hostArtifactPath: prepared.host.path,
      );
      expect(loads, 1);
      expect(bootstrap.state, ApplicationPluginState.ready);
      final backend = bootstrap.backends.single;
      expect(
        backend.state,
        InstalledBackendState.active,
        reason: '${backend.failure}',
      );
      expect(startupRecords.records, projected.records);
      final connection = backend.connection!;
      expect(connection.extensionExposures, isEmpty);
      final pairs = [
        (
          '$openaiRecordType.personal-openai',
          '$openaiCatalogId.personal-openai',
          'Personal',
        ),
        (
          '$openaiRecordType.work-openai',
          '$openaiCatalogId.work-openai',
          'Work Renamed',
        ),
        if (chatGptConfigured)
          (chatInference, chatCatalog, 'Subscription Chat'),
      ];
      expect(
        registry
            .providersFor(modelProviderCapability)
            .map((entry) => entry.id.value),
        pairs.map((pair) => pair.$1),
      );
      expect(
        registry
            .providersFor(modelCatalogCapability)
            .map((entry) => entry.id.value),
        pairs.map((pair) => pair.$2),
      );
      final exposures = connection.capabilityExposures;
      expect(exposures, hasLength(2 * pairs.length));
      final contexts = <String>{};
      for (final (inferenceId, catalogId, name) in pairs) {
        final inference = exposures.singleWhere(
          (e) => e.providerId == inferenceId,
        );
        final catalog = exposures.singleWhere((e) => e.providerId == catalogId);
        final context = inference.configurationContext;
        expect(context, matches(RegExp(r'^dynamic:[0-9]+$')));
        expect(contexts.add(context), isTrue);
        final common = {
          'displayName': name,
          'configurationContext': context,
          'rank': 0,
        };
        final target = {
          'providerId': inferenceId,
          'capabilityId': modelProviderCapability.id.value,
          'capabilityMajorVersion': modelProviderCapability.majorVersion,
        };
        expect(inference.toMap(), {
          ...common,
          ...target,
          'serviceId': modelProviderServiceId,
        });
        expect(catalog.toMap(), {
          ...common,
          'providerId': catalogId,
          'capabilityId': modelCatalogCapability.id.value,
          'capabilityMajorVersion': modelCatalogCapability.majorVersion,
          'serviceId': modelCatalogServiceId,
          'association': target,
        });
        final binding = registry.resolve(
          modelProviderCapability,
          providerId: ProviderId(inferenceId),
        );
        final associated = backend.resolveAssociatedProvider(
          modelCatalogCapability,
          associatedWith: binding,
        );
        expect(associated.provider.id.value, catalogId);
        expect(bootstrap.backendForProvider(binding), same(backend));
        expect(bootstrap.backendForProvider(associated), same(backend));
        expect(backend.associationFor(binding), isNull);
        expect(
          backend.associationFor(associated)!.isSameRegistration(binding),
          isTrue,
        );
      }
      expect(storage.calls, isEmpty);

      // Exact decoded contents are observed in an independent generic fixture,
      // not through an observation API or instrumentation in stock OpenAI.
      final observer = await bootstrap.host!.startPlugin(
        pluginId: 'dev.adele.test.record-observer',
        artifactUri: observerArtifact.uri,
        records: startupRecords.records,
      );
      addTearDown(observer.close);
      expect(observer.capabilityExposures, isEmpty);
      expect(observer.extensionExposures, isEmpty);
      expect(await observer.request('records', {}), {
        'records': projected.records,
      });
      final denied = await observer.request('read', {
        'collection': 'providers',
        'recordType': openaiRecordType,
        'recordId': 'work-openai',
        'slot': 'api-key',
      });
      _expectCredentialRedacted(denied);
      expect(denied, {
        'failure': 'notAuthorized',
        'display': 'Credential access failed (notAuthorized).',
      });
      expect(storage.calls, isEmpty);
      for (final id in ['work', 'personal']) {
        expect(await accountFile(id).readAsString(), persisted[id]);
      }

      // Read-only projection did not retire this owner's existing edit handle,
      // and later CRUD cannot mutate the already-running generation's copy.
      await settings.updateRecord(records['work']!, {
        ...records['work']!.values,
        'display-name': 'Work After Startup',
      });
      expect(await observer.request('records', {}), {
        'records': projected.records,
      });
      expect(storage.calls, isEmpty);

      // Keep the exact stock declaration/schema, replacing only executable test
      // code to retain P3b's direct selector/authorization regression coverage.
      await bootstrap.close();
      await observerArtifact.copy('${installationDirectory.path}/backend.aot');
      GlobalSettingsService? controlledReader;
      RecordCredentialService? controlledAssociations;
      final controlled = ApplicationPluginBootstrap(
        CapabilityRegistry(),
        ExtensionRegistry(),
        loadSettings: (prepared) async =>
            PreparedSettingsSnapshot.resolve(prepared),
        loadRecords: (prepared, owner) async {
          controlledReader = GlobalSettingsService(
            catalog: prepared.settings,
            records: prepared.records,
            roots: roots,
          );
          controlledAssociations = RecordCredentialService(
            settings: controlledReader!,
            credentials: credentials,
          );
          return controlledReader!.loadStartupRecords(prepared, owner);
        },
        credentialAssociations: () => controlledAssociations!,
      );
      addTearDown(() async {
        await controlled.close();
        await controlledAssociations?.close();
        await controlledReader?.close();
      });
      await controlled.start(
        installationRoot: installationRoot.path,
        dartaotruntimeExecutable: prepared.runtime,
        hostArtifactPath: prepared.host.path,
      );
      final controlledBackend = controlled.backends.single;
      expect(
        controlledBackend.state,
        InstalledBackendState.active,
        reason: '${controlledBackend.failure}',
      );
      expect(
        controlledBackend.installation.backendConsumedCredentialSlotsToJson(),
        installation.backendConsumedCredentialSlotsToJson(),
      );
      expect(storage.calls, isEmpty);
      final credentialConsumer = controlledBackend.connection!;
      expect(credentialConsumer.capabilityExposures, isEmpty);
      expect(credentialConsumer.extensionExposures, isEmpty);
      final snapshot = await credentialConsumer.request('snapshot', {}) as Map;
      _expectCredentialRedacted(snapshot);
      expect(
        snapshot['records'],
        unorderedEquals([
          for (final record in expectedRecords)
            if (record['id'] == 'work-openai')
              {
                ...record,
                'values': {
                  ...record['values']! as Map,
                  'display-name': 'Work After Startup',
                },
              }
            else
              record,
        ]),
      );
      for (final id in ['work', 'personal']) {
        final result =
            await credentialConsumer.request('read', {
                  'collection': 'providers',
                  'recordType': openaiRecordType,
                  'recordId': '$id-openai',
                  'slot': 'api-key',
                })
                as Map;
        expect(
          result.length == 1 && result['secret'] == 'test-only-$id-api-key',
          isTrue,
          reason: 'The stock declaration must authorize its exact association.',
        );
      }
      expect(storage.calls, ['read', 'read']);
      final foreign = await controlled.host!.startPlugin(
        pluginId: 'dev.adele.test.credential-consumer',
        artifactUri: observerArtifact.uri,
      );
      addTearDown(foreign.close);
      final foreignResult = await foreign.request('read', {
        'collection': 'providers',
        'recordType': openaiRecordType,
        'recordId': 'personal-openai',
        'slot': 'api-key',
      });
      _expectCredentialRedacted(foreignResult);
      expect(foreignResult, {
        'failure': 'notAuthorized',
        'display': 'Credential access failed (notAuthorized).',
      });
      expect(storage.calls, ['read', 'read']);
    });
  }
}

void _expectCredentialRedacted(Object? result) {
  final text = '$result';
  for (final forbidden in ['test-only-', 'cred_', '"secret"', '"reference"']) {
    expect(
      text.contains(forbidden),
      isFalse,
      reason: 'Credential content escaped its explicit authorized response.',
    );
  }
}
