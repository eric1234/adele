@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../../app/test/support/openai_provider_fixture.dart';

const _catalogConsumer = 'test.openai.catalog-consumer';

void main() {
  final prepared = PreparedOpenaiProvider(
    Directory.current.parent.parent.parent.parent,
  );
  late File consumerArtifact;
  setUpAll(() async {
    await prepared.prepare();
    consumerArtifact = await prepared.compileBackend(
      'app/test/fixtures/backend_capability_consumer.dart',
      'consumer.aot',
    );
  });

  Future<OpenaiProviderFixture> prepareProviders({
    bool chatGpt = false,
    bool consumeCatalog = false,
  }) async {
    final fixture = await prepared.prepareFixture(
      installConsumer: consumeCatalog
          ? (root) => _installCatalogConsumer(root, consumerArtifact)
          : null,
    );
    if (chatGpt) await fixture.configureChatGpt();
    return fixture;
  }

  prepared.applicationScenario(
    'Global Settings automatically publishes, updates and deletes '
    'an OpenAI account and its credential revisions on one AOT connection',
    (ui, fixture, _) async {
      final connection = fixture.connection;
      final host = fixture.bootstrap.host!;
      final personal = fixture.capture('personal');
      final work = fixture.capture('work');
      const name = 'Third account';
      await ui.draftAccount(name, '${fixture.origin}/third/responses');
      final file = fixture.providerFile('third-account.toml');
      expect(file.existsSync(), isFalse);
      final before = fixture.registry
          .providersFor(modelProviderCapability)
          .map((provider) => provider.id)
          .toSet();

      await ui.press('record-create-providers');
      final row = find.widgetWithText(ListTile, name);
      await ui.until(() => row.evaluate().isNotEmpty, 'create acknowledgement');
      final published = ConfigurationStore(
        fixture.roots,
      ).recordFile(collectionId: 'providers', fileName: 'third-account.toml');
      final id = published.load().document.readScalar(['recordId']) as String;
      expect(id, isNot('third-account'));
      expect(before, isNot(contains(ProviderId('$openaiRecordType.$id'))));
      expect(ui.key('record-providers-$id'), findsOneWidget);

      Future<ConfiguredBinding> current() async {
        await ui.status(id, 'Applied');
        expect(fixture.connection, same(connection));
        expect(fixture.bootstrap.host, same(host));
        expect(fixture.backend.validate, returnsNormally);
        personal.expectSame(fixture.capture('personal'));
        work.expectSame(fixture.capture('work'));
        expectCatalogAssociations(
          fixture.bootstrap,
          fixture.registry,
          recordIds: [id],
        );
        return fixture.captureRecord(id);
      }

      final created = await current();
      expect(created.catalog.provider.displayName, name);
      final contents = file.readAsStringSync();
      expect(contents, contains('recordId = "$id"'));
      expect(contents, contains('display-name = "Third account"'));
      expect(contents, contains('${fixture.origin}/third/responses'));
      expect(fixture.providerFile('$id.toml').existsSync(), isFalse);
      await fixture.expectFailure('not_configured', recordId: id);
      expect(fixture.requests, isEmpty);
      expect(fixture.storage.calls, isEmpty);

      await ui.expand(id);
      await ui.credential('check', id);
      await ui.store('set', id, 'test-third-key');
      final attached = await current();
      created.expectReplacement(attached);
      final reference = fixture.storage.values.keys.singleWhere(
        (key) => file.readAsStringSync().contains(key.value),
      );
      expect(
        (jsonDecode(fixture.storage.values[reference]!) as Map)['record'],
        id,
      );
      await fixture.expectRoutes(
        attached,
        'third',
        'test-third-key',
        reference,
      );

      await ui.update(
        id,
        'Renamed third',
        '${fixture.origin}/updated/responses',
      );
      final edited = await current();
      attached.expectReplacement(edited);
      await attached.expectRetired(fixture);
      final updatedContents = file.readAsStringSync();
      expect(updatedContents, contains('recordId = "$id"'));
      expect(updatedContents, contains('display-name = "Renamed third"'));
      expect(updatedContents, contains(reference.value));
      expect(fixture.providerFile('renamed-third.toml').existsSync(), isFalse);
      expect(edited.inference.provider.displayName, 'Renamed third');
      expect(edited.catalog.provider.displayName, 'Renamed third');
      await fixture.expectRoutes(
        edited,
        'updated',
        'test-third-key',
        reference,
      );

      // Ordinary record values and the exact protected reference are unchanged.
      final bytes = file.readAsBytesSync();
      await ui.credential('check', id);
      await ui.store('replace', id, 'test-replacement-key');
      final replaced = await current();
      edited.expectReplacement(replaced);
      expect(file.readAsBytesSync(), bytes);
      await edited.expectRetired(fixture);
      await fixture.expectRoutes(
        replaced,
        'updated',
        'test-replacement-key',
        reference,
      );

      await ui.credential('forget', id);
      await ui.credential('forget-confirm', id);
      final forgotten = await current();
      replaced.expectReplacement(forgotten);
      await replaced.expectRetired(fixture);
      final reads = fixture.storage.readReferences.length;
      final requests = fixture.requests.length;
      expect(fixture.storage.values.containsKey(reference), isFalse);
      await fixture.expectFailure('not_configured', recordId: id);
      await expectLater(
        forgotten.catalogClient.listModels(),
        throwsA(
          isA<ModelCatalogFailure>().having(
            (e) => e.code,
            'code',
            'unavailable',
          ),
        ),
      );
      expect(fixture.storage.readReferences, hasLength(reads));
      expect(fixture.requests, hasLength(requests));

      await ui.press('record-delete-providers-$id');
      await ui.press('record-delete-confirm-providers-$id');
      await ui.until(
        () => ui.key('record-providers-$id').evaluate().isEmpty,
        'delete acknowledgement',
      );
      await ui.status(id, 'Applied');
      expect(find.text('Deleted record: OpenAI API'), findsOneWidget);
      expect(file.existsSync(), isFalse);
      await forgotten.expectRetired(fixture);
      for (final (capability, providerId) in [
        (modelProviderCapability, '$openaiRecordType.$id'),
        (modelCatalogCapability, '$openaiCatalogId.$id'),
      ]) {
        expect(
          () => fixture.registry.resolve(
            capability,
            providerId: ProviderId(providerId),
          ),
          throwsA(isA<ProviderUnavailable>()),
        );
      }
      personal.expectSame(fixture.capture('personal'));
      work.expectSame(fixture.capture('work'));
      await fixture.expectRoutes(
        personal,
        'personal',
        'test-personal-key',
        fixture.reference('personal'),
      );
      expect(fixture.connection, same(connection));
      await ui.section('Preferences');
      await ui.section('Providers');
      expect(find.text('Deleted record: OpenAI API'), findsOneWidget);
      await ui.status(id, 'Applied');
    },
  );

  prepared.applicationScenario(
    'Global Settings creates, renames and deletes the exact ChatGPT pair',
    (ui, fixture, _) async {
      final host = fixture.bootstrap.host;
      final connection = fixture.connection;
      final work = fixture.capture('work'),
          personal = fixture.capture('personal');
      final hostIdentity = File(
        '${fixture.roots.localStateRoot}/plugins/openai/siwc/host-id',
      );
      await ui.press('records-add-providers');
      await ui.press('record-type-providers');
      await ui.tap(find.text('ChatGPT').last);
      await ui.enter(
        'record-input-providers-display-name',
        'Subscription Chat',
      );
      expect(ui.key('record-input-providers-endpoint'), findsNothing);
      await ui.press('record-create-providers');
      await ui.until(
        () => find
            .widgetWithText(ListTile, 'Subscription Chat')
            .evaluate()
            .isNotEmpty,
        'create ChatGPT record',
      );
      final record = ConfigurationStore(fixture.roots).recordFile(
        collectionId: 'providers',
        fileName: 'subscription-chat.toml',
      );
      final id = record.load().document.readScalar(['recordId']) as String;
      await ui.status(id, 'Applied', type: openaiSiwcType);
      final created = fixture.captureSiwc(id);
      expect(created.inference.provider.displayName, 'Subscription Chat');
      expect(created.catalog.provider.displayName, 'Subscription Chat');
      await ui.expand(id);
      expect(find.text('ChatGPT authentication'), findsOneWidget);
      expect(find.text('Credential presentation unavailable.'), findsOneWidget);
      expect(find.text('Check status'), findsNothing);
      await ui.press('record-edit-providers-$id');
      await ui.enter('record-input-providers-$id-display-name', 'Renamed Chat');
      await ui.press('record-save-providers-$id');
      await ui.until(
        () => ui.enabled('record-edit-providers-$id'),
        'rename acknowledgement',
      );
      await ui.status(id, 'Applied', type: openaiSiwcType);
      final renamed = fixture.captureSiwc(id);
      expect(renamed.inference.provider.displayName, 'Renamed Chat');
      expect(renamed.catalog.provider.displayName, 'Renamed Chat');
      created.expectReplacement(renamed);
      await created.expectRetired(fixture);
      expect(record.load().document.readScalar(['recordId']), id);
      await ui.press('record-delete-providers-$id');
      await ui.press('record-delete-confirm-providers-$id');
      await ui.until(
        () => ui.key('record-providers-$id').evaluate().isEmpty,
        'delete acknowledgement',
      );
      await ui.status(id, 'Applied', type: openaiSiwcType);
      expect(find.text('Deleted record: ChatGPT'), findsOneWidget);
      expect(
        fixture.providerFile('subscription-chat.toml').existsSync(),
        false,
      );
      await renamed.expectRetired(fixture);
      for (final binding in [renamed.inference, renamed.catalog]) {
        expect(
          () => fixture.registry.resolve(
            binding.provider.capability,
            providerId: binding.provider.id,
          ),
          throwsA(isA<ProviderUnavailable>()),
        );
      }
      work.expectSame(fixture.capture('work'));
      personal.expectSame(fixture.capture('personal'));
      expect(fixture.connection, same(connection));
      expect(fixture.bootstrap.host, same(host));
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
      expect(hostIdentity.existsSync(), false);
    },
  );

  for (final chatGpt in [false, true]) {
    test('real configured Work and Personal use only their own HTTP authority '
        '(ChatGPT: $chatGpt)', () async {
      final fixture = await prepareProviders(chatGpt: chatGpt);
      await fixture.start();
      final connection = fixture.connection;
      final exposures = connection.capabilityExposures;
      expect(exposures, hasLength(chatGpt ? 5 : 4));
      expect(
        exposures
            .where((entry) => entry.providerId.startsWith('$openaiRecordType.'))
            .map((entry) => entry.providerId),
        ['$openaiRecordType.personal-openai', '$openaiRecordType.work-openai'],
      );
      final contexts = configuredContexts(connection);
      expect(exposures.map((entry) => entry.configurationContext).toSet(), {
        ...contexts.values,
        if (chatGpt) 'chatgpt-experimental',
      });
      expect(fixture.bootstrap.backends, hasLength(1));
      expect(fixture.storage.calls, isEmpty);
      expectProviderRedacted(exposures.map((entry) => entry.toMap()));

      // Creating the generated invocation does not perform a credential read.
      final work = fixture.invoke('work', model: 'personal-openai');
      expect(fixture.storage.calls, isEmpty);
      final workEvents = await work.toList();
      expectProviderCompleted(workEvents, '/work/responses');
      expect(fixture.storage.readReferences, [fixture.reference('work')]);
      expect(fixture.requests.single['path'], '/work/responses');
      expect(
        fixture.requests.single['authorization'] == 'Bearer test-work-key',
        isTrue,
      );
      expect(fixture.requests.single['account'], isNull);

      expectProviderCompleted(
        await fixture.invoke('personal', model: 'work-openai').toList(),
        '/personal/responses',
      );
      expect(fixture.storage.readReferences, [
        fixture.reference('work'),
        fixture.reference('personal'),
      ]);
      expect(fixture.requests.last['path'], '/personal/responses');
      expect(
        fixture.requests.last['authorization'] == 'Bearer test-personal-key',
        isTrue,
      );
      expect(fixture.requests.last['account'], isNull);
      expect(
        (fixture.requests.first['body']! as Map)['model'],
        'personal-openai',
      );
      expect((fixture.requests.last['body']! as Map)['model'], 'work-openai');
      for (final request in fixture.requests) {
        expectProviderRedacted(jsonEncode(request['body']));
        expect(
          (request['body']! as Map).keys,
          isNot(
            anyElement(
              isIn([
                'recordId',
                'configurationContext',
                'providerId',
                'accountId',
              ]),
            ),
          ),
        );
      }
      if (chatGpt) {
        expectProviderCompleted(
          await fixture.invokeChatGpt().toList(),
          '/chatgpt/responses',
        );
        expect(
          fixture.requests.last['authorization'] == 'Bearer test-chatgpt-token',
          isTrue,
        );
        expect(fixture.requests.last['account'], 'test-chatgpt-account');
        expect(fixture.storage.calls, ['read', 'read']);
      }
      expectProviderCompleted(
        await fixture.invoke('work').toList(),
        '/work/responses',
      );
      expect(
        fixture.requests.last['authorization'] == 'Bearer test-work-key',
        isTrue,
      );
      expect(fixture.storage.calls, ['read', 'read', 'read']);
      expect(connection.capabilityExposures, exposures);
    });
  }

  test('independent AOT catalog consumer keeps exact accounts and fresh models '
      'with explicit and omitted inference effort', () async {
    final fixture = await prepareProviders(chatGpt: true, consumeCatalog: true);
    await fixture.start();
    final connection = fixture.connection;
    expect(connection.capabilityExposures, hasLength(5));
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    expect(await fixture.catalogCall('discover', _catalogQuery), {
      'ok': true,
      'providers': [_catalogProvider('personal'), _catalogProvider('work')],
    });
    for (final id in [
      openaiRecordType,
      openaiChatGptId,
      '$openaiCatalogId.absent',
    ]) {
      expect(
        await fixture.catalogCall('resolve', {
          ..._catalogQuery,
          'providerId': id,
        }),
        {'ok': true, 'provider': null},
      );
    }
    for (final id in ['work', 'personal']) {
      await fixture.selectCatalog(id);
    }
    expect(fixture.storage.calls, isEmpty);
    expect(fixture.requests, isEmpty);

    expectProviderCompleted(
      await fixture.invoke('work', model: 'gpt-5.4').toList(),
      '/work/responses',
    );
    final inferenceBefore = fixture.requests.single;
    expect(inferenceBefore['authorization'], 'Bearer test-work-key');
    expect((inferenceBefore['body']! as Map)['model'], 'gpt-5.4');
    expect((inferenceBefore['body']! as Map)['reasoning'], {'summary': 'auto'});
    expect(await fixture.listModels('work'), _catalogSnapshot(['work-model']));
    expect(fixture.storage.readReferences, [
      fixture.reference('work'),
      fixture.reference('work'),
    ]);
    expect(
      await fixture.listModels('personal'),
      _catalogSnapshot(['personal-model']),
    );
    fixture.catalogModels['/work/models'] = ['Work/Exact-2026', ' work-alias '];
    expect(
      await fixture.listModels('work'),
      _catalogSnapshot(['Work/Exact-2026', ' work-alias ']),
    );
    fixture.catalogModels['/work/models'] = [];
    expect(await fixture.listModels('work'), _catalogSnapshot([]));
    expect(
      await fixture.listModels('personal'),
      _catalogSnapshot(['personal-model']),
    );
    expect(fixture.storage.readReferences, [
      for (final id in ['work', 'work', 'personal', 'work', 'work', 'personal'])
        fixture.reference(id),
    ]);
    final catalogRequests = fixture.requests.skip(1).toList();
    expect(catalogRequests, hasLength(5));
    for (final (index, id) in [
      'work',
      'personal',
      'work',
      'work',
      'personal',
    ].indexed) {
      expect(catalogRequests[index], {
        'method': 'GET',
        'authority': Uri.parse(
          fixture.records[id]!.values['endpoint']! as String,
        ).authority,
        'path': '/$id/models',
        'query': '',
        'authorization': 'Bearer test-$id-key',
        'account': null,
        'accept': 'application/json',
        'body': '',
      });
    }
    expect(
      catalogRequests.first['authority'],
      isNot(catalogRequests[1]['authority']),
    );
    expectProviderCompleted(
      await fixture
          .invoke(
            'work',
            model: 'gpt-5.4',
            reasoningEffort: ModelReasoningEffort.high,
          )
          .toList(),
      '/work/responses',
    );
    expect(fixture.requests.last, {
      ...inferenceBefore,
      'body': {
        ...inferenceBefore['body']! as Map,
        'reasoning': {'summary': 'auto', 'effort': 'high'},
      },
    });
    expect(fixture.storage.readReferences.last, fixture.reference('work'));
    expectProviderCompleted(
      await fixture.invoke('work', model: 'gpt-5.4').toList(),
      '/work/responses',
    );
    expect(fixture.requests.last, inferenceBefore);
    expectProviderCompleted(
      await fixture
          .invoke('personal', reasoningEffort: ModelReasoningEffort.none)
          .toList(),
      '/personal/responses',
    );
    expect(fixture.requests.last['authorization'], 'Bearer test-personal-key');
    expect((fixture.requests.last['body']! as Map)['model'], 'same-model');
    expect((fixture.requests.last['body']! as Map)['reasoning'], {
      'effort': 'none',
    });
    expect(fixture.storage.readReferences.last, fixture.reference('personal'));
    expect(
      await fixture.listModels('personal'),
      _catalogSnapshot(['personal-model']),
    );
    expectProviderCompleted(
      await fixture.invokeChatGpt().toList(),
      '/chatgpt/responses',
    );
    expect(fixture.requests.last['authorization'], 'Bearer test-chatgpt-token');
    expect(fixture.requests.last['account'], 'test-chatgpt-account');
    expect(fixture.connection, same(connection));
  });

  test(
    'missing, invalid, unavailable and uncertain credentials never fall back',
    () async {
      final fixture = await prepareProviders(
        chatGpt: true,
        consumeCatalog: true,
      );
      final workReference = fixture.reference('work');
      final original = fixture.storage.values.remove(workReference)!;
      // A missing local key at fresh startup still advertises an independent route.
      await fixture.start();
      expect(fixture.connection.capabilityExposures, hasLength(5));
      await fixture.selectCatalog('work');
      expect(fixture.storage.calls, isEmpty);
      Future<void> expectCredentialFailure(String code) async {
        final requests = fixture.requests.length;
        await fixture.expectFailure(code);
        _expectCatalogFailure(await fixture.listModels('work'), 'unavailable');
        expect(fixture.requests, hasLength(requests));
      }

      await expectCredentialFailure('missing_locally');
      expect(fixture.requests, isEmpty);
      expectProviderCompleted(
        await fixture.invoke('personal').toList(),
        '/personal/responses',
      );
      expectProviderCompleted(
        await fixture.invokeChatGpt().toList(),
        '/chatgpt/responses',
      );

      fixture.storage.values[workReference] = 'invalid-protected-test-work-key';
      await expectCredentialFailure('invalid_binding');
      fixture.storage.values[workReference] =
          fixture.storage.values[fixture.reference('personal')]!;
      await expectCredentialFailure('invalid_binding');
      fixture.storage.values[workReference] = original;
      fixture.storage.failureReference = workReference;
      fixture.storage.failure = const CredentialFailure(
        CredentialFailureKind.unavailable,
      );
      await expectCredentialFailure('storage_unavailable');
      fixture.storage.failure = StateError('native diagnostic test-work-key');
      await expectCredentialFailure('access_failed');
      fixture.storage.failure = null;
      fixture.storage.writeFailure = StateError(
        'uncertain write test-work-key',
      );
      await expectLater(
        fixture.credentials.replace(workReference, CredentialSecret(original)),
        throwsA(isA<CredentialFailure>()),
      );
      fixture.storage.writeFailure = null;
      final reads = fixture.storage.readReferences.length;
      await expectCredentialFailure('reconciliation_required');
      expect(fixture.storage.readReferences, hasLength(reads));
      expect(
        fixture.requests.where((entry) => entry['path'] == '/work/responses'),
        isEmpty,
      );
      expect(
        fixture.requests.where((entry) => entry['path'] == '/work/models'),
        isEmpty,
      );
      expectProviderCompleted(
        await fixture.invoke('personal').toList(),
        '/personal/responses',
      );
      expectProviderCompleted(
        await fixture.invokeChatGpt().toList(),
        '/chatgpt/responses',
      );
    },
  );

  test('catalog rejects an invalid delivered API key before HTTP', () async {
    final fixture = await prepareProviders(chatGpt: true, consumeCatalog: true);
    fixture.records['work'] = (await fixture.associations.replace(
      fixture.records['work']!,
      RecordCredentialSlotId('api-key'),
      CredentialSecret('test-work-key\ninvalid-header'),
    )).record;
    fixture.storage.calls.clear();
    fixture.storage.readReferences.clear();
    await fixture.start();
    await fixture.selectCatalog('work');
    expect(fixture.storage.calls, isEmpty);
    _expectCatalogFailure(await fixture.listModels('work'), 'unavailable');
    expect(fixture.requests, isEmpty);
    expect(fixture.storage.readReferences, [fixture.reference('work')]);
    await fixture.selectCatalog('personal');
    expect(
      await fixture.listModels('personal'),
      _catalogSnapshot(['personal-model']),
    );
    expect(fixture.requests.single['path'], '/personal/models');
  });

  for (final suffix in ['custom', 'responses?api-version=private']) {
    test('catalog rejects unsupported $suffix before credentials while '
        'inference keeps its endpoint', () async {
      final fixture = await prepareProviders(consumeCatalog: true);
      fixture.records['work'] = await fixture.settings
          .updateRecord(fixture.records['work']!, {
            ...fixture.records['work']!.values,
            'endpoint': '${fixture.origin}/work/$suffix',
          });
      await fixture.start();
      await fixture.selectCatalog('work');
      _expectCatalogFailure(
        await fixture.listModels('work'),
        'unsupported_discovery',
      );
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
      expectProviderCompleted(
        await fixture.invoke('work').toList(),
        '/work/${suffix.split('?').first}',
      );
      expect(fixture.storage.readReferences, [fixture.reference('work')]);
      expect(
        fixture.requests.single['query'],
        suffix.contains('?') ? 'api-version=private' : '',
      );
      expect(fixture.requests.single['authorization'], 'Bearer test-work-key');
    });
  }

  test(
    'real catalog HTTP failures cross the AOT facade safely without fallback',
    () async {
      final fixture = await prepareProviders(
        chatGpt: true,
        consumeCatalog: true,
      );
      await fixture.start();
      await fixture.selectCatalog('work');
      fixture.catalogStatus = HttpStatus.unauthorized;
      fixture.catalogBody = {
        'error': 'test-work-key ${fixture.origin}/work/models cred_private',
      };
      final rejected = await fixture.listModels('work');
      _expectCatalogFailure(rejected, 'authentication');
      expect(jsonEncode(rejected), isNot(contains(fixture.origin)));
      fixture.catalogStatus = HttpStatus.ok;
      fixture.catalogBody = {
        'object': 'list',
        'data': [
          {'object': 'model', 'id': 123, 'owned_by': 'test-work-key'},
        ],
      };
      _expectCatalogFailure(
        await fixture.listModels('work'),
        'malformed_response',
      );
      fixture.catalogBody = null;
      expect(
        await fixture.listModels('work'),
        _catalogSnapshot(['work-model']),
      );
      expect(fixture.requests.map((request) => request['path']), [
        '/work/models',
        '/work/models',
        '/work/models',
      ]);
      expect(
        fixture.storage.readReferences,
        List.filled(3, fixture.reference('work')),
      );
      expectProviderCompleted(
        await fixture.invoke('work').toList(),
        '/work/responses',
      );
    },
  );

  test('catalog retirement fences a pending protected credential result before '
      'HTTP', () async {
    final fixture = await prepareProviders(consumeCatalog: true);
    await fixture.start();
    await fixture.selectCatalog('work');
    final gate = fixture.storage.gate = ProviderReadGate();
    addTearDown(gate.release);
    final pending = fixture.listModels('work');
    await gate.entered.future;
    expect(fixture.requests, isEmpty);
    fixture.connection.revokeInfrastructureContext();
    _expectCatalogFailure(await pending, 'unavailable');
    await fixture.connection.close();
    gate.release();
    await gate.returned.future;
    // Drain the uncancelable read after retirement, not a timer-based guess.
    await fixture.backendAssociations.single.close();
    expect(fixture.requests, isEmpty);
    expect((await fixture.listModels('work'))['ok'], isFalse);
    expect(fixture.storage.readReferences, [fixture.reference('work')]);
    expect(fixture.consumer.isClosed, isFalse);
  });

  test(
    'catalog retirement closes an admitted HTTP connection and retained access',
    () async {
      final fixture = await prepareProviders(consumeCatalog: true);
      await fixture.start();
      await fixture.selectCatalog('work');
      final accepted = fixture.pendingCatalogSocket = Completer<Socket>();
      final pending = fixture.listModels('work');
      final socket = await accepted.future;
      addTearDown(socket.destroy);
      final disconnected = Completer<void>();
      final subscription = socket.listen(
        (_) {},
        onDone: disconnected.complete,
        onError: disconnected.completeError,
      );
      addTearDown(subscription.cancel);
      await fixture.connection.close();
      final result = await pending;
      expect(result['ok'], isFalse);
      expectProviderRedacted(result);
      await disconnected.future.timeout(const Duration(seconds: 10));
      expect((await fixture.listModels('work'))['ok'], isFalse);
      expect(fixture.requests.single['path'], '/work/models');
      expect(fixture.storage.readReferences, [fixture.reference('work')]);
      expect(fixture.consumer.isClosed, isFalse);
    },
  );

  for (final mutation in ['replace', 'endpoint', 'forget', 'recreate']) {
    test(
      '$mutation stays stale without explicit refresh until a fresh generation',
      () async {
        final fixture = await prepareProviders();
        await fixture.start();
        final oldConnection = fixture.connection;
        final oldClient = fixture.client('work-openai');
        expectProviderCompleted(
          await fixture.invoke('work').toList(),
          '/work/responses',
        );
        final slot = RecordCredentialSlotId('api-key');
        var record = fixture.records['work']!;
        switch (mutation) {
          case 'replace':
            record = (await fixture.associations.replace(
              record,
              slot,
              CredentialSecret('test-replacement-key'),
            )).record;
          case 'endpoint':
            record = await fixture.settings.updateRecord(record, {
              ...record.values,
              'display-name': 'Work Renamed',
              'endpoint': '${fixture.origin}/updated/responses',
            });
          case 'forget':
            record = (await fixture.associations.forget(record, slot)).record;
          case 'recreate':
            record = (await fixture.associations.forget(record, slot)).record;
            await fixture.settings.deleteRecord(record);
            record = await fixture.settings.createRecord(
              RecordTypeId(openaiRecordType),
              ConfigurationRecordId('work-openai'),
              {
                'display-name': 'Recreated',
                'endpoint': '${fixture.origin}/updated/responses',
              },
            );
            record = (await fixture.associations.attach(
              record,
              slot,
              CredentialSecret('test-replacement-key'),
            )).record;
        }
        fixture.records['work'] = record;
        fixture.storage.calls.clear();
        await fixture.expectFailure('stale_configuration');
        expect(fixture.storage.calls, isEmpty);
        expect(fixture.requests, hasLength(1));
        expectProviderCompleted(
          await fixture.invoke('personal').toList(),
          '/personal/responses',
        );
        expect(
          oldConnection.capabilityExposures
              .singleWhere(
                (entry) => entry.providerId == '$openaiRecordType.work-openai',
              )
              .displayName,
          'OpenAI Work',
        );

        await fixture.restart();
        expect(fixture.storage.calls, isEmpty);
        expect(oldConnection.isClosed, isTrue);
        await expectLater(
          oldClient.invoke(providerRequest('same-model')).toList(),
          throwsA(isA<PluginConnectionClosed>()),
        );
        if (mutation == 'forget') {
          await fixture.expectFailure('not_configured');
        } else {
          final updated = mutation == 'endpoint' || mutation == 'recreate';
          expectProviderCompleted(
            await fixture.invoke('work').toList(),
            updated ? '/updated/responses' : '/work/responses',
          );
          final key = mutation == 'replace' || mutation == 'recreate'
              ? 'test-replacement-key'
              : 'test-work-key';
          expect(
            fixture.requests.last['authorization'] == 'Bearer $key',
            isTrue,
          );
        }
      },
    );
  }

  test(
    'explicit refresh adds a third record without touching live siblings',
    () async {
      final fixture = await prepareProviders(
        chatGpt: true,
        consumeCatalog: true,
      );
      await fixture.start();
      final work = fixture.capture('work');
      final personal = fixture.capture('personal');
      final chatGpt = fixture.registry.resolve(
        modelProviderCapability,
        providerId: ProviderId(openaiChatGptId),
      );
      var third = await fixture.settings.createRecord(
        RecordTypeId(openaiRecordType),
        ConfigurationRecordId('third-openai'),
        {
          'display-name': 'Third OpenAI',
          'endpoint': '${fixture.origin}/third/responses',
        },
      );
      third = (await fixture.associations.attach(
        third,
        RecordCredentialSlotId('api-key'),
        CredentialSecret('test-third-key'),
      )).record;
      fixture.records['third'] = third;
      fixture.catalogModels['/third/models'] = ['third-model'];
      final thirdReference = fixture.storage.values.entries
          .singleWhere(
            (entry) =>
                (jsonDecode(entry.value) as Map)['record'] == 'third-openai',
          )
          .key;
      expect(
        () => fixture.client('third-openai'),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(await fixture.catalogCall('discover', _catalogQuery), {
        'ok': true,
        'providers': [_catalogProvider('personal'), _catalogProvider('work')],
      });
      fixture.storage.calls.clear();
      fixture.storage.readReferences.clear();
      expect(
        await fixture.refresh('third-openai'),
        refreshResult('applied', 'added', cleanupPending: false),
      );
      expect(
        fixture.registry.providersFor(modelProviderCapability),
        hasLength(4),
      );
      expect(
        fixture.registry.providersFor(modelCatalogCapability),
        hasLength(3),
      );
      expectCatalogAssociations(
        fixture.bootstrap,
        fixture.registry,
        recordIds: ['personal-openai', 'third-openai', 'work-openai'],
      );
      expect(await fixture.catalogCall('discover', _catalogQuery), {
        'ok': true,
        'providers': [
          _catalogProvider('personal'),
          _catalogProvider('third', displayName: 'Third OpenAI'),
          _catalogProvider('work'),
        ],
      });
      work.expectSame(fixture.capture('work'));
      personal.expectSame(fixture.capture('personal'));
      expect(
        chatGpt.isSameRegistration(
          fixture.registry.resolve(
            modelProviderCapability,
            providerId: ProviderId(openaiChatGptId),
          ),
        ),
        isTrue,
      );
      await fixture.selectCatalog('third');
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.requests, isEmpty);
      expectProviderCompleted(
        await fixture.invoke('third').toList(),
        '/third/responses',
      );
      expect(
        await fixture.listModels('third'),
        _catalogSnapshot(['third-model']),
      );
      expect(fixture.storage.readReferences, [thirdReference, thirdReference]);
      expect(fixture.requests.map((entry) => entry['authorization']), [
        'Bearer test-third-key',
        'Bearer test-third-key',
      ]);
    },
  );

  test('explicit refresh replaces endpoint and display with exact fresh routes '
      'while Personal and ChatGPT retain their bindings', () async {
    final fixture = await prepareProviders(chatGpt: true, consumeCatalog: true);
    await fixture.start();
    final old = fixture.capture('work');
    final personal = fixture.capture('personal');
    final chatGpt = fixture.registry.resolve(
      modelProviderCapability,
      providerId: ProviderId(openaiChatGptId),
    );
    final chatGptClient = ModelProviderServiceClient(chatGpt.streamChannel);
    await fixture.selectCatalog('work', slot: 'old-work');
    await fixture.selectCatalog('personal');
    fixture.records['work'] = await fixture.settings
        .updateRecord(fixture.records['work']!, {
          ...fixture.records['work']!.values,
          'display-name': 'Renamed Work',
          'endpoint': '${fixture.origin}/updated/responses',
        });
    fixture.catalogModels['/updated/models'] = ['updated-model'];
    await fixture.expectFailure('stale_configuration');
    _expectCatalogFailure(await fixture.listModels('old-work'), 'unavailable');
    expect(fixture.requests, isEmpty);
    expect(fixture.storage.calls, isEmpty);
    expect(old.inference.provider.displayName, 'OpenAI Work');
    expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
    final fresh = fixture.capture('work');
    old.expectReplacement(fresh);
    expect(fresh.inference.provider.displayName, 'Renamed Work');
    expect(fresh.catalog.provider.displayName, 'Renamed Work');
    await old.expectRetired(fixture);
    final staleCatalog = await fixture.listModels('old-work');
    expect(staleCatalog['ok'], isFalse);
    expectProviderRedacted(staleCatalog);
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    expect(await fixture.catalogCall('discover', _catalogQuery), {
      'ok': true,
      'providers': [
        _catalogProvider('personal'),
        _catalogProvider('work', displayName: 'Renamed Work'),
      ],
    });
    await fixture.selectCatalog('work');
    expect(fixture.storage.calls, isEmpty);
    expect(fixture.requests, isEmpty);
    expectProviderCompleted(
      await fixture.invoke('work').toList(),
      '/updated/responses',
    );
    expect(
      await fixture.listModels('work'),
      _catalogSnapshot(['updated-model']),
    );
    expect(fixture.requests.map((entry) => entry['path']), [
      '/updated/responses',
      '/updated/models',
    ]);
    expect(fixture.requests.map((entry) => entry['authorization']).toSet(), {
      'Bearer test-work-key',
    });
    expect(
      fixture.storage.readReferences,
      List.filled(2, fixture.reference('work')),
    );
    personal.expectSame(fixture.capture('personal'));
    expectProviderCompleted(
      await personal.inferenceClient
          .invoke(providerRequest('same-model'))
          .toList(),
      '/personal/responses',
    );
    expect(
      await fixture.listModels('personal'),
      _catalogSnapshot(['personal-model']),
    );
    expect(fixture.requests.last['authorization'], 'Bearer test-personal-key');
    expect(
      chatGpt.isSameRegistration(
        fixture.registry.resolve(
          modelProviderCapability,
          providerId: ProviderId(openaiChatGptId),
        ),
      ),
      isTrue,
    );
    expectProviderCompleted(
      await chatGptClient.invoke(providerRequest('same-model')).toList(),
      '/chatgpt/responses',
    );
    expect(fixture.requests.last['authorization'], 'Bearer test-chatgpt-token');
    expect(fixture.requests.last['account'], 'test-chatgpt-account');
    expect(fixture.storage.readReferences, [
      fixture.reference('work'),
      fixture.reference('work'),
      fixture.reference('personal'),
      fixture.reference('personal'),
    ]);
  });

  test('external rename requires explicit refresh but preserves the configured '
      'provider IDs and protected credential association', () async {
    final fixture = await prepareProviders();
    await fixture.start();
    final old = fixture.capture('work');
    final personal = fixture.capture('personal');
    final reference = fixture.reference('work');
    final protected = fixture.storage.values[reference]!;
    await fixture.expectRoutes(old, 'work', 'test-work-key', reference);

    final file = fixture.workFile;
    final bytes = await file.readAsBytes();
    expect(utf8.decode(bytes), contains('recordId = "work-openai"'));
    final renamed = await file.rename('${file.parent.path}/engineering.toml');

    old.expectSame(fixture.capture('work'));
    await fixture.expectFailure('stale_configuration');
    expect(fixture.storage.calls, ['read', 'read']);
    expect(fixture.requests, hasLength(2));

    expect(
      await fixture.refresh('work-openai'),
      refreshResult('applied', 'replaced'),
    );
    final fresh = fixture.capture('work');
    old.expectReplacement(fresh);
    await old.expectRetired(fixture);
    personal.expectSame(fixture.capture('personal'));
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    await fixture.expectRoutes(fresh, 'work', 'test-work-key', reference);
    expect(fixture.storage.values[reference] == protected, isTrue);
    expect(await renamed.readAsBytes(), bytes);
    expect(await file.exists(), isFalse);
  });

  test('explicit same-reference Replace refreshes a live credential scope even '
      'when nonsecret record bytes are unchanged', () async {
    final fixture = await prepareProviders(consumeCatalog: true);
    await fixture.start();
    // First refresh obtains a live scope rather than the startup capture.
    expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
    final old = fixture.capture('work');
    await fixture.selectCatalog('work', slot: 'old-work');
    expectProviderCompleted(
      await fixture.invoke('work').toList(),
      '/work/responses',
    );
    final reference = fixture.reference('work');
    final bytes = await fixture.workFile.readAsBytes();
    final values = fixture.records['work']!.values;
    final protected = fixture.storage.values[reference];
    fixture.records['work'] = (await fixture.associations.replace(
      fixture.records['work']!,
      RecordCredentialSlotId('api-key'),
      CredentialSecret('test-replacement-key'),
    )).record;
    expect(await fixture.workFile.readAsBytes(), bytes);
    expect(fixture.records['work']!.values, values);
    expect(fixture.storage.values.keys, contains(reference));
    expect(fixture.storage.values[reference], isNot(protected));
    fixture.storage.calls.clear();
    fixture.storage.readReferences.clear();
    await fixture.expectFailure('stale_configuration');
    _expectCatalogFailure(await fixture.listModels('old-work'), 'unavailable');
    expect(fixture.storage.calls, isEmpty);
    expect(fixture.requests, hasLength(1));
    expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
    old.expectReplacement(fixture.capture('work'));
    await old.expectRetired(fixture);
    expect((await fixture.listModels('old-work'))['ok'], isFalse);
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    await fixture.selectCatalog('work');
    expectProviderCompleted(
      await fixture.invoke('work').toList(),
      '/work/responses',
    );
    expect(await fixture.listModels('work'), _catalogSnapshot(['work-model']));
    expect(fixture.storage.readReferences, [reference, reference]);
    expect(fixture.requests.skip(1).map((entry) => entry['authorization']), [
      'Bearer test-replacement-key',
      'Bearer test-replacement-key',
    ]);
  });

  test(
    'explicit Forget refresh keeps a configured route but denies both services '
    'without vault reads or HTTP',
    () async {
      final fixture = await prepareProviders(consumeCatalog: true);
      await fixture.start();
      final old = fixture.capture('work');
      fixture.records['work'] = (await fixture.associations.forget(
        fixture.records['work']!,
        RecordCredentialSlotId('api-key'),
      )).record;
      fixture.storage.calls.clear();
      fixture.storage.readReferences.clear();
      await fixture.expectFailure('stale_configuration');
      expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
      old.expectReplacement(fixture.capture('work'));
      await old.expectRetired(fixture);
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      await fixture.selectCatalog('work');
      await fixture.expectFailure('not_configured');
      _expectCatalogFailure(await fixture.listModels('work'), 'unavailable');
      expect(fixture.storage.calls, isEmpty);
      expect(fixture.storage.readReferences, isEmpty);
      expect(fixture.requests, isEmpty);
      expectProviderCompleted(
        await fixture.invoke('personal').toList(),
        '/personal/responses',
      );
      expect(
        fixture.requests.single['authorization'],
        'Bearer test-personal-key',
      );
    },
  );

  test('explicit deletion refresh removes discovery without retargeting held '
      'bindings and repeated absence is a no-op', () async {
    final fixture = await prepareProviders(consumeCatalog: true);
    await fixture.start();
    final old = fixture.capture('work');
    final personal = fixture.capture('personal');
    await fixture.selectCatalog('work');
    fixture.records['work'] = (await fixture.associations.forget(
      fixture.records['work']!,
      RecordCredentialSlotId('api-key'),
    )).record;
    await fixture.settings.deleteRecord(fixture.records['work']!);
    fixture.storage.calls.clear();
    fixture.storage.readReferences.clear();
    old.expectSame(fixture.capture('work'));
    expect(await fixture.refresh(), refreshResult('applied', 'retired'));
    await old.expectRetired(fixture);
    expect(
      () => fixture.client('work-openai'),
      throwsA(isA<ProviderUnavailable>()),
    );
    expect((await fixture.listModels('work'))['ok'], isFalse);
    expect(
      await fixture.catalogCall('resolve', {
        ..._catalogQuery,
        'providerId': '$openaiCatalogId.work-openai',
      }),
      {'ok': true, 'provider': null},
    );
    expect(await fixture.catalogCall('discover', _catalogQuery), {
      'ok': true,
      'providers': [_catalogProvider('personal')],
    });
    expect(
      fixture.registry
          .providersFor(modelProviderCapability)
          .map((entry) => entry.id.value),
      ['$openaiRecordType.personal-openai'],
    );
    expect(
      await fixture.refresh(),
      refreshResult('noChange', 'already_absent'),
    );
    personal.expectSame(fixture.capture('personal'));
    expectCatalogAssociations(
      fixture.bootstrap,
      fixture.registry,
      recordIds: ['personal-openai'],
    );
    expect(fixture.storage.calls, isEmpty);
    expect(fixture.requests, isEmpty);
  });

  test(
    'partial malformed collection cannot be mistaken for target deletion',
    () async {
      final fixture = await prepareProviders(consumeCatalog: true);
      await fixture.start();
      final old = fixture.capture('work');
      final personal = fixture.capture('personal');
      await fixture.selectCatalog('work');
      final malformed = fixture.providerFile('malformed.toml');
      await malformed.writeAsString(
        'invalid = [ # test-work-key ${fixture.origin}',
      );
      expect(
        await fixture.refresh('missing-openai'),
        refreshResult('failed', 'incomplete_observation'),
      );
      old.expectSame(fixture.capture('work'));
      // Even when the target really disappears, a partial scan is not deletion evidence.
      fixture.records['work'] = (await fixture.associations.forget(
        fixture.records['work']!,
        RecordCredentialSlotId('api-key'),
      )).record;
      await fixture.settings.deleteRecord(fixture.records['work']!);
      fixture.storage.calls.clear();
      fixture.storage.readReferences.clear();
      expect(
        await fixture.refresh(),
        refreshResult('failed', 'incomplete_observation'),
      );
      old.expectSame(fixture.capture('work'));
      personal.expectSame(fixture.capture('personal'));
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      expect(await fixture.catalogCall('discover', _catalogQuery), {
        'ok': true,
        'providers': [_catalogProvider('personal'), _catalogProvider('work')],
      });
      await fixture.expectFailure('stale_configuration');
      _expectCatalogFailure(await fixture.listModels('work'), 'unavailable');
      expect(fixture.requests, isEmpty);
      expect(fixture.storage.calls, isEmpty);
      await malformed.delete();
      expect(await fixture.refresh(), refreshResult('applied', 'retired'));
      await old.expectRetired(fixture);
    },
  );

  test(
    'admitted inference and catalog HTTP finish on old routes across refresh '
    'while fresh requests use the replacement',
    () async {
      final fixture = await prepareProviders(consumeCatalog: true);
      await fixture.start();
      // Hold work on a live captured scope, not only the startup authority.
      expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
      final old = fixture.capture('work');
      await fixture.selectCatalog('work', slot: 'old-work');
      final inferenceGate = ProviderHttpGate();
      final catalogGate = ProviderHttpGate();
      addTearDown(inferenceGate.release);
      addTearDown(catalogGate.release);
      fixture.responseGates['/work/responses'] = inferenceGate;
      fixture.responseGates['/work/models'] = catalogGate;
      var inferenceSettled = false;
      var catalogSettled = false;
      final inference = old.inferenceClient
          .invoke(providerRequest('old-model'))
          .toList()
          .then((events) {
            inferenceSettled = true;
            return events;
          });
      await inferenceGate.entered.future;
      final catalog = fixture.listModels('old-work').then((result) {
        catalogSettled = true;
        return result;
      });
      await catalogGate.entered.future;
      expect(fixture.requests.map((entry) => entry['authorization']), [
        'Bearer test-work-key',
        'Bearer test-work-key',
      ]);
      fixture.records['work'] = (await fixture.associations.replace(
        fixture.records['work']!,
        RecordCredentialSlotId('api-key'),
        CredentialSecret('test-replacement-key'),
      )).record;
      fixture.records['work'] = await fixture.settings
          .updateRecord(fixture.records['work']!, {
            ...fixture.records['work']!.values,
            'endpoint': '${fixture.origin}/fresh/responses',
          });
      fixture.catalogModels['/fresh/models'] = ['fresh-model'];
      expect(
        await fixture.refresh().timeout(const Duration(seconds: 10)),
        refreshResult('applied', 'replaced', cleanupPending: true),
      );
      old.expectReplacement(fixture.capture('work'));
      await old.expectRetired(fixture);
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      await fixture.selectCatalog('work', slot: 'fresh-work');
      expectProviderCompleted(
        await fixture.invoke('work').toList(),
        '/fresh/responses',
      );
      expect(
        await fixture.listModels('fresh-work'),
        _catalogSnapshot(['fresh-model']),
      );
      expect(fixture.requests.map((entry) => entry['path']), [
        '/work/responses',
        '/work/models',
        '/fresh/responses',
        '/fresh/models',
      ]);
      expect(fixture.requests.skip(2).map((entry) => entry['authorization']), [
        'Bearer test-replacement-key',
        'Bearer test-replacement-key',
      ]);
      expect(inferenceSettled, isFalse);
      expect(catalogSettled, isFalse);
      inferenceGate.release();
      catalogGate.release();
      expectProviderCompleted(await inference, '/work/responses');
      expect(await catalog, _catalogSnapshot(['work-model']));
      expect((await fixture.listModels('old-work'))['ok'], isFalse);
      expect(fixture.requests, hasLength(4));
      await old.expectRetired(fixture);
    },
  );

  test('more than eight explicit replacements release captures for continued '
      'inference and catalog success', () async {
    final fixture = await prepareProviders(chatGpt: true, consumeCatalog: true);
    await fixture.start();
    final personal = fixture.capture('personal');
    final chatGpt = fixture.registry.resolve(
      modelProviderCapability,
      providerId: ProviderId(openaiChatGptId),
    );
    var previous = fixture.capture('work');
    final reference = fixture.reference('work');
    final bytes = await fixture.workFile.readAsBytes();
    for (var revision = 0; revision < 12; revision++) {
      fixture.records['work'] = (await fixture.associations.replace(
        fixture.records['work']!,
        RecordCredentialSlotId('api-key'),
        CredentialSecret('test-rotation-$revision-key'),
      )).record;
      expect(await fixture.workFile.readAsBytes(), bytes);
      fixture.storage.calls.clear();
      fixture.storage.readReferences.clear();
      expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
      final current = fixture.capture('work');
      previous.expectReplacement(current);
      await previous.expectRetired(fixture);
      personal.expectSame(fixture.capture('personal'));
      expect(
        chatGpt.isSameRegistration(
          fixture.registry.resolve(
            modelProviderCapability,
            providerId: ProviderId(openaiChatGptId),
          ),
        ),
        isTrue,
      );
      expectCatalogAssociations(fixture.bootstrap, fixture.registry);
      await fixture.selectCatalog('work');
      expectProviderCompleted(
        await fixture.invoke('work').toList(),
        '/work/responses',
      );
      expect(
        await fixture.listModels('work'),
        _catalogSnapshot(['work-model']),
      );
      expect(fixture.storage.readReferences, [reference, reference]);
      expect(
        fixture.requests
            .skip(revision * 2)
            .map((entry) => entry['authorization']),
        [
          'Bearer test-rotation-$revision-key',
          'Bearer test-rotation-$revision-key',
        ],
      );
      expect(
        fixture.registry.providersFor(modelProviderCapability),
        hasLength(3),
      );
      expect(
        fixture.registry.providersFor(modelCatalogCapability),
        hasLength(2),
      );
      previous = current;
    }
    expect(fixture.requests, hasLength(24));
    expectProviderCompleted(
      await fixture.invokeChatGpt().toList(),
      '/chatgpt/responses',
    );
    expect(fixture.requests.last['authorization'], 'Bearer test-chatgpt-token');
  });

  test('invalid explicit refresh selectors and endpoints fail safely without '
      'replacing valid registrations', () async {
    final fixture = await prepareProviders(consumeCatalog: true);
    await fixture.start();
    final old = fixture.capture('work');
    final personal = fixture.capture('personal');
    // Prepared connections reserve the control service. Keep testing OpenAI's
    // own wire-level validation using the same binary with no prepared grants.
    expect(
      () => fixture.connection.channelFor(
        fixture.connection.defaultConfigurationContext,
        openaiConfigurationService,
      ),
      throwsStateError,
    );
    final raw = await fixture.bootstrap.host!.startPlugin(
      pluginId: 'test.openai.raw-control',
      artifactUri: prepared.openai.uri,
      startupArgumentsOnly: true,
    );
    addTearDown(raw.close);
    final rawControl = raw.channelFor(
      raw.defaultConfigurationContext,
      openaiConfigurationService,
    );
    Future<Object?> invalidRequest(Map<String, Object?> payload) async {
      final result = await rawControl.request(
        'refreshConfiguredProvider',
        payload,
      );
      expectProviderRedacted(result);
      return result;
    }

    for (final payload in <Map<String, Object?>>[
      {},
      {
        'recordId': 'work-openai',
        'endpoint': '${fixture.origin}/test-work-key',
      },
      {'recordId': 'work-openai', 'secret': 'test-work-key'},
    ]) {
      expect(
        await invalidRequest(payload),
        refreshResult('failed', 'invalid_request'),
      );
    }
    for (final id in <Object?>[
      null,
      42,
      '',
      '../work-openai',
      ' work-openai ',
      'bad\nrecord',
      'a' * 257,
    ]) {
      expect(
        await invalidRequest({'recordId': id}),
        refreshResult('failed', 'invalid_record_id'),
      );
    }
    old.expectSame(fixture.capture('work'));
    fixture.records['work'] = await fixture.settings.updateRecord(
      fixture.records['work']!,
      {
        ...fixture.records['work']!.values,
        'display-name': 'Unpublished Work',
        'endpoint': 'http://public.example.invalid/test-work-key?private=value',
      },
    );
    expect(
      await fixture.refresh(),
      refreshResult('failed', 'invalid_configuration'),
    );
    old.expectSame(fixture.capture('work'));
    personal.expectSame(fixture.capture('personal'));
    expect(old.inference.provider.displayName, 'OpenAI Work');
    expectCatalogAssociations(fixture.bootstrap, fixture.registry);
    expect(fixture.requests, isEmpty);
    expect(fixture.storage.calls, isEmpty);
    await fixture.expectFailure('stale_configuration');
    expect(fixture.requests, isEmpty);
    expect(fixture.storage.calls, isEmpty);
  });

  for (final suffix in ['custom', 'responses?api-version=private']) {
    test(
      'explicit refresh to unsupported catalog endpoint $suffix keeps inference usable',
      () async {
        final fixture = await prepareProviders(consumeCatalog: true);
        await fixture.start();
        final old = fixture.capture('work');
        fixture.records['work'] = await fixture.settings
            .updateRecord(fixture.records['work']!, {
              ...fixture.records['work']!.values,
              'endpoint': '${fixture.origin}/work/$suffix',
            });
        expect(await fixture.refresh(), refreshResult('applied', 'replaced'));
        old.expectReplacement(fixture.capture('work'));
        await old.expectRetired(fixture);
        expectCatalogAssociations(fixture.bootstrap, fixture.registry);
        await fixture.selectCatalog('work');
        _expectCatalogFailure(
          await fixture.listModels('work'),
          'unsupported_discovery',
        );
        expect(fixture.requests, isEmpty);
        expect(fixture.storage.calls, isEmpty);
        expectProviderCompleted(
          await fixture.invoke('work').toList(),
          '/work/${suffix.split('?').first}',
        );
        expect(
          fixture.requests.single['authorization'],
          'Bearer test-work-key',
        );
        expect(
          fixture.requests.single['query'],
          suffix.contains('?') ? 'api-version=private' : '',
        );
        expect(fixture.storage.readReferences, [fixture.reference('work')]);
      },
    );
  }

  test(
    'invalid configured endpoint isolates only that record from siblings',
    () async {
      final fixture = await prepareProviders(chatGpt: true);
      fixture.records['work'] = await fixture.settings
          .updateRecord(fixture.records['work']!, {
            'display-name': 'Invalid Work',
            'endpoint': 'http://public.example.invalid/private',
          });
      await fixture.start();
      expect(
        fixture.connection.capabilityExposures.map((entry) => entry.providerId),
        unorderedEquals([
          '$openaiRecordType.personal-openai',
          '$openaiCatalogId.personal-openai',
          openaiChatGptId,
        ]),
      );
      expect(
        () => fixture.client('work-openai'),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(fixture.storage.calls, isEmpty);
      expectProviderCompleted(
        await fixture.invoke('personal').toList(),
        '/personal/responses',
      );
      expectProviderCompleted(
        await fixture.invokeChatGpt().toList(),
        '/chatgpt/responses',
      );
      expect(fixture.storage.readReferences, [fixture.reference('personal')]);
    },
  );

  test(
    'new records stay invisible without explicit refresh or restart',
    () async {
      final fixture = await prepareProviders();
      await fixture.start();
      await fixture.settings.createRecord(
        RecordTypeId(openaiRecordType),
        ConfigurationRecordId('new-openai'),
        {'display-name': 'New OpenAI'},
      );
      expect(
        () => fixture.client('new-openai'),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(fixture.connection.capabilityExposures, hasLength(4));
      await fixture.restart();
      expect(fixture.connection.capabilityExposures, hasLength(6));
      await fixture.expectFailure('not_configured', recordId: 'new-openai');
      expect(fixture.requests, isEmpty);
    },
  );

  for (final retire in [false, true]) {
    test('pending OS credential result cannot start HTTP after '
        '${retire ? 'retirement' : 'cancellation'}', () async {
      final fixture = await prepareProviders();
      await fixture.start();
      final gate = fixture.storage.gate = ProviderReadGate();
      addTearDown(gate.release);
      final events = <ModelProviderEvent>[];
      final settled = Completer<void>();
      final subscription = fixture
          .invoke('work')
          .listen(
            events.add,
            onError: (Object error) {
              expect(error, isA<PluginConnectionClosed>());
              expectProviderRedacted(error);
              if (!settled.isCompleted) settled.complete();
            },
            onDone: () {
              if (!settled.isCompleted) settled.complete();
            },
          );
      await gate.entered.future;
      expect(fixture.requests, isEmpty);
      // Settings I/O remains usable while protected storage is awaiting unlock.
      await fixture.settings.load();
      expect(gate.returned.isCompleted, isFalse);
      Future<void>? closing;
      if (retire) {
        fixture.connection.revokeInfrastructureContext();
        await settled.future;
        expect(
          events.single.terminal!.failure!.providerCode,
          'openai_credential_generation_unavailable',
        );
        closing = fixture.bootstrap.close();
      } else {
        await subscription.cancel();
        expect(events, isEmpty);
      }
      gate.release();
      await gate.returned.future;
      if (retire) {
        await closing;
      } else {
        // The next completed reverse read is a deterministic late-result barrier.
        expectProviderCompleted(
          await fixture.invoke('personal').toList(),
          '/personal/responses',
        );
        await fixture.bootstrap.close();
      }
      expect(
        fixture.requests.where((entry) => entry['path'] == '/work/responses'),
        isEmpty,
      );
    });
  }
}

extension on ProviderSettings {
  Future<void> draftAccount(String name, String endpoint) async {
    await press('records-add-providers');
    await press('record-type-providers');
    await tap(find.text('OpenAI API').last);
    await enter('record-input-providers-display-name', name);
    await enter('record-input-providers-endpoint', endpoint);
  }

  Future<void> store(String action, String id, String secret) async {
    await credential(action, id);
    await enter('credential-input-providers-$id-api-key', secret);
    await credential('submit', id);
    await until(
      () => enabled('credential-replace-providers-$id-api-key'),
      'credential acknowledgement',
    );
  }
}

extension on OpenaiProviderFixture {
  PluginBackendConnection get consumer => bootstrap.backends
      .singleWhere(
        (entry) => entry.installation.metadata.id.value == _catalogConsumer,
      )
      .connection!;

  Future<void> configureChatGpt() async {
    final credentialFile = File('${directory.path}/chatgpt.json');
    String encode(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final idToken =
        '${encode({'alg': 'none'})}.${encode({
          'https://api.openai.com/auth': {'chatgpt_account_id': 'test-chatgpt-account'},
        })}.';
    await credentialFile.writeAsString(
      jsonEncode({
        'version': 1,
        'instances': {
          'configured-integration': {
            'revision': 1,
            'credential': {
              'idToken': idToken,
              'accessToken': 'test-chatgpt-token',
              'refreshToken': 'test-chatgpt-refresh',
              'accountId': 'test-chatgpt-account',
              'fedRamp': false,
            },
          },
        },
      }),
    );
    startupArguments[openaiId] = [
      '--chatgpt-only',
      jsonEncode({
        'credentialFile': credentialFile.path,
        'clientId': 'test-public-client',
        'instanceId': 'configured-integration',
        'issuer': origin,
        'endpoint': '$origin/chatgpt/responses',
      }),
    ];
  }

  Future<Map<String, Object?>> catalogCall(
    String method, [
    Map<String, Object?> payload = const {},
  ]) async => Map<String, Object?>.from(
    await consumer
            .channelFor(consumer.defaultConfigurationContext, 'test.controller')
            .request(method, payload)
        as Map,
  );

  Future<void> selectCatalog(String id, {String? slot}) async {
    expect(
      await catalogCall('resolve', {
        ..._catalogQuery,
        'providerId': '$openaiCatalogId.$id-openai',
        'slot': slot ?? id,
      }),
      {
        'ok': true,
        'provider': _catalogProvider(
          id,
          displayName: records[id]!.values['display-name']! as String,
        ),
        'requestOnly': true,
      },
    );
  }

  Future<Map<String, Object?>> listModels(String id) =>
      catalogCall('listModels', {'slot': id});

  ModelProviderServiceClient client(String recordId) =>
      ModelProviderServiceClient(
        registry
            .resolve(
              modelProviderCapability,
              providerId: ProviderId('$openaiRecordType.$recordId'),
            )
            .streamChannel,
      );

  Stream<ModelProviderEvent> invoke(
    String id, {
    String model = 'same-model',
    ModelReasoningEffort? reasoningEffort,
  }) => client(
    '$id-openai',
  ).invoke(providerRequest(model, reasoningEffort: reasoningEffort));

  Stream<ModelProviderEvent> invokeChatGpt() => ModelProviderServiceClient(
    registry
        .resolve(
          modelProviderCapability,
          providerId: ProviderId(openaiChatGptId),
        )
        .streamChannel,
  ).invoke(providerRequest('same-model'));

  Future<void> expectFailure(
    String code, {
    String recordId = 'work-openai',
  }) async {
    final events = await client(
      recordId,
    ).invoke(providerRequest('same-model')).toList();
    expect(events, hasLength(1));
    final terminal = events.single.terminal!;
    expect(terminal.settlement, ModelProviderSettlement.failed);
    expect(terminal.failure!.providerCode, 'openai_credential_$code');
    expect(
      terminal.failure!.kind,
      isNot(ModelProviderFailureKind.authentication),
    );
    expectProviderRedacted([
      terminal.failure!.providerCode,
      terminal.failure!.providerMessage,
      terminal.failure!.providerDetails,
      terminal.nativeState,
      terminal.affinityState,
    ]);
  }
}

final _catalogQuery = {
  'capabilityId': modelCatalogCapability.id.value,
  'majorVersion': modelCatalogCapability.majorVersion,
  'expectedServiceId': modelCatalogServiceId,
};

Map<String, Object?> _catalogProvider(String id, {String? displayName}) => {
  'capabilityId': modelCatalogCapability.id.value,
  'majorVersion': modelCatalogCapability.majorVersion,
  'providerId': '$openaiCatalogId.$id-openai',
  'pluginId': openaiId,
  'displayName':
      displayName ?? (id == 'work' ? 'OpenAI Work' : 'OpenAI Personal'),
  'serviceId': modelCatalogServiceId,
};

Map<String, Object?> _catalogSnapshot(List<String> ids) => {
  'ok': true,
  'models': [
    for (final id in ids)
      {
        'modelId': id,
        'displayName': null,
        'description': null,
        'supportedReasoningEfforts': null,
      },
  ],
};

void _expectCatalogFailure(Map<String, Object?> result, String code) {
  expect(result['ok'], isFalse);
  expect(result['type'], 'declared');
  expect(result['code'], code);
  expect(result['message'], isNotEmpty);
  expect(result['details'], isEmpty);
  expectProviderRedacted(result);
}

Future<void> _installCatalogConsumer(
  String installationRoot,
  File consumerArtifact,
) async {
  final consumerDirectory = await Directory(
    '$installationRoot/catalog-consumer',
  ).create(recursive: true);
  await consumerArtifact.copy('${consumerDirectory.path}/backend.aot');
  await File(
    '${consumerDirectory.path}/adele_plugin.installation.json',
  ).writeAsString(
    jsonEncode({
      'manifestVersion': 1,
      'metadata': {
        'id': _catalogConsumer,
        'version': '1',
        'displayName': 'Catalog consumer',
      },
      'components': {
        'backend': {
          'artifact': 'backend.aot',
          'consumesCapabilities': [
            {
              'id': modelCatalogCapability.id.value,
              'majorVersion': modelCatalogCapability.majorVersion,
            },
          ],
        },
      },
    }),
  );
}
