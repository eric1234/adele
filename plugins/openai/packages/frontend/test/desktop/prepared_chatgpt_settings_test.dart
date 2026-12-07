@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_configuration_store/adele_configuration_store.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:adele_ui/settings_credential_presentation.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import '../../../../../../app/test/support/openai_provider_fixture.dart';
import '../../../../../../app/tool/openai_activity_frontend_compiler.dart';
import '../../../backend/test/support/managed_siwc_peer.dart';

const _saved = 'previously-authorized';
const _name = 'Shared Chat';
const _check = 'Check status';
const _empty = 'No ChatGPT account connected.';
const _identity = 'Signed in. ChatGPT plan use is not authorized.';
const _plan = 'Signed in. ChatGPT plan use is authorized locally.';
const _account = 'Account: example@example.invalid';
const _interrupted = 'Authentication was interrupted. Recovery is required.';
const _signedOut = 'Signed out of ChatGPT.';
const _continue = 'Continue with ChatGPT';
const _cancel = 'Cancel authorization';

void main() {
  final root = Directory.current.parent.parent.parent.parent;
  final prepared = PreparedOpenaiProvider(root);
  late List<int> stock;

  setUpAll(() async {
    await prepared.prepare(
      entrypoint: 'app/test/core/fixtures/openai_siwc_loopback.dart',
    );
    stock = await compileOpenAiActivityFrontend(repositoryRoot: root);
  });

  Future<(OpenaiProviderFixture, ManagedSiwcPeer)> setup(
    List<int> bytes,
  ) async {
    final host = await prepared.prepareFixture(frontend: bytes);
    final peer = await ManagedSiwcPeer.start(now: DateTime.now);
    addTearDown(peer.close);
    host.startupArguments[openaiId] = ['${peer.port}', '${host.server.port}'];
    return (host, peer);
  }

  Future<void> withSettings(
    OpenaiProviderFixture host,
    WidgetTester tester,
    Future<void> Function(ProviderSettings) exercise, {
    List<ProviderReadGate> captureGates = const [],
  }) async {
    final app = NativeAdeleRuntime(
      localStateRoot: () => host.roots.localStateRoot,
    );
    await host.withApplication(tester, app, (ui, _) async {
      // Backend and frontend activation are independent. Wait for the actual
      // named registration before requesting a fresh mount, not for a delay.
      await ui.until(
        () => app.extensions
            .discover(settingsCredentialPresentationContributions)
            .any((r) => r.id.value == '$openaiId.authentication'),
        'stock credential presentation registration',
      );
      await exercise(ui);
    }, gates: captureGates);
  }

  Future<void> seedAuthorized(OpenaiProviderFixture host, String id) async {
    // Trusted arrangement only for tests that start in a previous lifetime.
    await host.start();
    final auth = ChatGptAuthenticationServiceClient(
      host.connection.channelFor(
        host.connection.defaultConfigurationContext,
        chatGptAuthenticationServiceId,
      ),
    );
    final result = await auth
        .authorize(
          ChatGptRecord(recordId: id),
          ChatGptAuthorizationIntent.initial,
        )
        .single;
    expect(result.outcome, ChatGptOutcome.planAuthorized);
    await host.bootstrap.close();
    host.storage.clearCalls();
  }

  testWidgets(
    'normal Settings checks only the selected saved ChatGPT provider',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      final earlier = await host.settings.createRecord(
        RecordTypeId(openaiSiwcType),
        ConfigurationRecordId(_saved),
        {'display-name': 'Original name'},
      );
      await host.settings.updateRecord(earlier, {'display-name': _name});

      await seedAuthorized(host, _saved);
      final network = peer.requests;
      final savedFile = host.providerFile('original-name.toml');
      final savedText = savedFile.readAsStringSync();
      final reference = host.storage.values.keys.singleWhere(
        (ref) => savedText.contains(ref.value),
      );
      final vault = Map.of(host.storage.values);

      void expectNoMutation() {
        // Compare in process; do not include a protected envelope in a failure.
        expect(mapEquals(host.storage.values, vault), isTrue);
        expect(savedFile.readAsStringSync() == savedText, isTrue);
        expect(host.requests, isEmpty);
        expect(peer.requests, network);
        expect(peer.browserCalls, 1);
        expect(peer.refreshCalls, 0);
        expect(peer.models, isEmpty);
        expect(peer.responses, isEmpty);
        expect(peer.revocations, isEmpty);
      }

      await withSettings(host, tester, (ui) async {
        final saved = host.captureSiwc(_saved);
        final work = host.capture('work');
        Finder slot(String id) =>
            ui.key('credential-slot-providers-$id-session');
        Finder inSlot(String id, Finder matching) =>
            find.descendant(of: slot(id), matching: matching);
        Finder label(String id, String text) => inSlot(id, find.text(text));

        expect(host.storage.calls, isEmpty);
        expectNoMutation();
        await ui.press('records-add-providers');
        await ui.press('record-type-providers');
        await ui.tap(find.text('ChatGPT').last);
        await ui.enter('record-input-providers-display-name', _name);
        expect(ui.enabled('record-create-providers'), isTrue);
        expect(find.text(_check, skipOffstage: false), findsNothing);
        final file = host.providerFile('shared-chat.toml');
        expect(file.existsSync(), isFalse);
        await ui.press('record-create-providers');
        await ui.until(
          () => find.widgetWithText(ListTile, _name).evaluate().length == 2,
          'two saved records with the same display name',
        );
        final records = await host.settings.loadRecords(
          RecordCollectionId('providers'),
        );
        final id = records.records
            .singleWhere((r) => r.fileName == 'shared-chat.toml')
            .id
            .value;
        expect(id, isNot(_saved));
        final createdText = file.readAsStringSync();
        await ui.status(id, 'Applied', type: openaiSiwcType);
        final created = host.captureSiwc(id);
        await ui.expand(id);
        await ui.expand(_saved);
        for (final record in [id, _saved]) {
          expect(label(record, 'ChatGPT authentication'), findsOneWidget);
          expect(label(record, _check), findsOneWidget);
          expect(label(record, 'Connect account'), findsNothing);
          expect(inSlot(record, find.byType(TextField)), findsNothing);
        }
        expect(host.storage.calls, isEmpty);
        expectNoMutation();

        await ui.tap(label(id, _check));
        await ui.until(
          () => label(id, _empty).evaluate().isNotEmpty,
          'unconnected record status',
        );
        expect(label(_saved, _empty), findsNothing);
        expect(host.storage.calls, isEmpty);

        final gate = host.storage.gate = ProviderReadGate();
        try {
          await ui.tap(label(_saved, _check));
          await gate.entered.future.timeout(const Duration(seconds: 10));
          expect(label(_saved, 'Checking local status...'), findsOneWidget);
          expect(label(id, _empty), findsOneWidget);
          expect(ui.enabled('record-edit-providers-$id'), isTrue);
        } finally {
          gate.release();
        }
        await ui.until(
          () => label(_saved, _plan).evaluate().isNotEmpty,
          'previously authorized record status',
        );
        expect(label(id, _plan), findsNothing);
        expect(label(_saved, _account), findsOneWidget);
        expect(label(id, _account), findsNothing);
        expect(label(id, _empty), findsOneWidget);
        expectProviderRedacted(
          tester
              .widgetList<Text>(inSlot(_saved, find.byType(Text)))
              .map((t) => t.data),
        );
        expect(host.storage.calls, ['read']);
        expect(host.storage.readReferences, [reference]);
        expect(file.readAsStringSync() == createdText, isTrue);
        saved.expectSame(host.captureSiwc(_saved));
        created.expectSame(host.captureSiwc(id));
        work.expectSame(host.capture('work'));
        expectNoMutation();

        // An actual backend retirement withdraws the two mounted checks, not
        // ordinary Settings or a manual slot's independent credential controls.
        await host.connection.close();
        final unavailable = find.text('Credential presentation unavailable.');
        await ui.until(
          () => unavailable.evaluate().length == 2,
          'retired backend presentations',
        );
        expect(find.text(_check), findsNothing);
        await ui.expand('work-openai');
        await ui.credential('check', 'work-openai');
        expect(
          ui.enabled('credential-replace-providers-work-openai-api-key'),
          isTrue,
        );
        expect(host.storage.readReferences, [
          reference,
          host.reference('work'),
        ]);
        await ui.press('record-edit-providers-$id');
        await ui.enter('record-input-providers-$id-display-name', 'Other chat');
        await ui.press('record-save-providers-$id');
        await ui.until(
          () => ui.enabled('record-edit-providers-$id'),
          'rename acknowledgement',
        );
        expect(find.widgetWithText(ListTile, 'Other chat'), findsOneWidget);
        await ui.press('record-delete-providers-$id');
        await ui.press('record-delete-confirm-providers-$id');
        await ui.until(
          () => ui.key('record-providers-$id').evaluate().isEmpty,
          'delete acknowledgement',
        );
        expect(file.existsSync(), isFalse);
      });
      expectNoMutation();
    }),
  );

  testWidgets(
    'first plan sign-in publishes from the original mount despite self-attachment',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      final file = ConfigurationStore(
        host.roots,
      ).recordFile(collectionId: 'providers', fileName: 'settings-chat.toml');
      final hostId = File(
        '${host.roots.localStateRoot}/plugins/openai/siwc/host-id',
      );
      await withSettings(host, tester, (ui) async {
        final panel = await _Panel.create(ui, host);
        final id = panel.id;
        late String attached;
        final input = 'record-input-providers-$id-display-name';
        final save = 'record-save-providers-$id';
        final created = host.captureSiwc(id);
        await ui.press('record-edit-providers-$id');
        await ui.enter(input, 'My saved ChatGPT');
        await ui.press(save);
        await ui.until(
          () => find
              .widgetWithText(ListTile, 'My saved ChatGPT')
              .evaluate()
              .isNotEmpty,
          'ordinary name saved',
        );
        await ui.status(id, 'Applied', type: openaiSiwcType);
        final cold = host.captureSiwc(id), work = host.capture('work');
        created.expectReplacement(cold);
        final ordinary = file.load().document;
        expect(panel.text('Your account and privacy'), findsOneWidget);
        expect(
          panel.contains('protected storage on this device'),
          findsOneWidget,
        );
        expect(panel.contains('context are sent to OpenAI'), findsOneWidget);
        expect(panel.text('Connect account'), findsNothing);
        await panel.check(_empty);
        expect(panel.text(_account), findsNothing);
        await panel.tap('Connect account');
        expect(
          panel.contains('Create a registration for this saved provider'),
          findsOneWidget,
        );
        await panel.tap('Back');
        expect(host.storage.calls, isEmpty);
        expect(hostId.existsSync(), isFalse);
        expect(peer.requests, 0);
        expect(host.requests, isEmpty);

        // Retain an ordinary callback from before attachment, not just the
        // subsequently disabled widget, and leave an unsaved draft to protect.
        await ui.press('record-edit-providers-$id');
        await ui.enter(input, 'Must not be written');
        final staleSave = tester
            .widget<ButtonStyleButton>(ui.key(save))
            .onPressed!;
        final reservation = host.storage.verifyNextWrite = ProviderReadGate();
        host.storage.verifyManagedState = 'P';
        final browser = peer.browserGate = ManagedPeerGate();
        try {
          await panel.authorize('Connect account');
          await ui.until(
            () => reservation.entered.isCompleted,
            'protected reservation verification',
          );
          expect(peer.browserCalls, 0);
          reservation.release();
          await ui.until(
            () => browser.entered.isCompleted,
            'held initial authorization',
          );
          final document = file.load().document;
          final reference =
              document.readScalar(['credentials', 'session']) as String;
          attached = document.source;
          expect(
            attached ==
                ordinary.ensureTable(['credentials']).setScalar([
                  'credentials',
                  'session',
                ], reference).source,
            isTrue,
          );
          expect(peer.matchesHost(hostId.readAsStringSync()), isTrue);
          expect(peer.issued, 0);
          expect(peer.requestedConsent, [false]);
          await panel.wait(_cancel);
          await ui.until(
            () => !ui.enabled(save),
            'stale ordinary save disabled',
          );
          expect(ui.enabled('record-delete-providers-$id'), isFalse);
          expect(
            find.textContaining(
              'Reload before making further changes to this record.',
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: ui.key('record-providers-$id'),
              matching: find.text('Runtime application: Applied'),
            ),
            findsNothing,
          );
          staleSave();
          await tester.pump();
          expect(file.load().document.source == attached, isTrue);
          await ui.press('records-reload-providers');
          await ui.press('records-reload-cancel-providers');
          expect(
            tester.widget<TextField>(ui.key(input)).controller!.text,
            'Must not be written',
          );
          expect(panel.text(_cancel), findsOneWidget);
          await ui.expand('work-openai');
          await ui.credential('check', 'work-openai');
          expect(
            ui.enabled('credential-replace-providers-work-openai-api-key'),
            isTrue,
          );
          await host.expectRoutes(
            work,
            'work',
            'test-work-key',
            host.reference('work'),
          );
          cold.expectSame(host.captureSiwc(id));
        } finally {
          reservation.release();
          browser.release();
        }
        // Terminal feedback must reach the SAME mount despite its stale saved
        // baseline. An extra status request would have no remaining authority.
        await panel.wait('ChatGPT account connected with plan permission.');
        expect(panel.text(_plan), findsOneWidget);
        expect(panel.text(_account), findsOneWidget);
        expect(
          panel.text('Reload Settings before another authentication action.'),
          findsOneWidget,
        );
        expect(panel.text(_check), findsNothing);
        panel.expectRedacted();
        expect(peer.models, isEmpty);
        expect(peer.responses, isEmpty);
        final authorized = host.captureSiwc(id);
        cold.expectReplacement(authorized);
        await _consume(authorized, peer, 1);
        expect(peer.browserCalls, 1);
        expect(peer.issued, 1);
        expect(peer.refreshCalls, 0);
        expect(peer.badRequests, 0);
        expect(file.load().document.source == attached, isTrue);
        work.expectSame(host.capture('work'));
        expect(ui.enabled(save), isFalse);
        await ui.press('records-reload-providers');
        await ui.press('records-reload-confirm-providers');
        await panel.wait(_check);
        expect(ui.enabled('record-edit-providers-$id'), isTrue);
        expect(ui.key(input), findsNothing);
        expect(panel.text(_account), findsNothing);
        authorized.expectSame(host.captureSiwc(id));
      });
    }),
  );

  testWidgets(
    'identity-only sign-in, enable plan, durable reopen, returning sign-in and Forget',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      final file = ConfigurationStore(
        host.roots,
      ).recordFile(collectionId: 'providers', fileName: 'settings-chat.toml');
      late String id, attached;
      await withSettings(host, tester, (ui) async {
        final panel = await _Panel.create(ui, host);
        id = panel.id;
        final cold = host.captureSiwc(id);
        peer.grantPlan = false;
        await panel.check(_empty);
        await panel.authorize('Connect account');
        await panel.wait('ChatGPT account connected without plan permission.');
        expect(panel.text(_identity), findsOneWidget);
        expect(panel.text(_account), findsOneWidget);
        attached = file.load().document.source;
        final identity = host.captureSiwc(id);
        cold.expectReplacement(identity);
        final traffic = peer.requests;
        final denied = await identity.inferenceClient
            .invoke(providerRequest('fixture-model'))
            .toList();
        expect(
          denied.single.terminal!.failure!.providerCode,
          'siwc_permission',
        );
        await expectLater(
          identity.catalogClient.listModels(),
          throwsA(isA<ModelCatalogFailure>()),
        );
        expect(peer.requests, traffic);
        await ui.press('records-reload-providers');
        await panel.wait(_check);
        expect(panel.text(_account), findsNothing);
        await panel.check(_identity);

        // Requesting plan consent is not itself a returned plan grant.
        await panel.authorize(
          'Enable plan access',
          consent: 'Ask OpenAI for plan permission',
        );
        await panel.wait('ChatGPT account connected without plan permission.');
        expect(panel.text(_plan), findsNothing);
        peer.grantPlan = true;
        await panel.authorize('Enable plan access');
        await panel.wait(_plan);
        expect(panel.text(_account), findsOneWidget);
        expect(peer.requestedConsent, [false, true, true]);
        expect(peer.models, isEmpty);
        expect(peer.responses, isEmpty);
        final authorized = host.captureSiwc(id);
        identity.expectReplacement(authorized);
        await _consume(authorized, peer, 3); // No ordinary save or apply.
        expect(file.load().document.source == attached, isTrue);
      });

      // New application, EVC mount, worker and backend generation over the same
      // store. Neither startup nor the consent notice reads protected contents.
      final traffic = peer.requests;
      final durable = Map.of(host.storage.values);
      host.storage.clearCalls();
      await withSettings(host, tester, (ui) async {
        final panel = _Panel(ui, id);
        await ui.expand(id);
        await panel.wait(_check);
        expect(panel.text(_account), findsNothing);
        expect(host.storage.calls, isEmpty);
        expect(peer.requests, traffic);
        expect(mapEquals(durable, host.storage.values), isTrue);
        await panel.check(_plan);
        expect(panel.text(_account), findsOneWidget);
        expect(peer.requests, traffic);
        expect(host.storage.calls, ['read']);
        final reference = host.storage.readReferences.single;
        expect(attached.contains(reference.value), isTrue);
        await _consume(host.captureSiwc(id), peer, 3);
        expect(panel.text('Forget association'), findsNothing);
        await panel.authorize(
          'Reconnect account',
          consent: "Reuse this provider's registration",
        );
        await panel.wait('ChatGPT account connected with plan permission.');
        expect(peer.requestedConsent, [false, true, true, false]);
        await _consume(host.captureSiwc(id), peer, 4);

        await panel.tap('Sign out');
        expect(peer.revocations, isEmpty);
        await panel.tap('Confirm sign-out');
        await panel.wait(_signedOut);
        expect(panel.text(_account), findsNothing);
        expect(peer.revocations, unorderedEquals([3, 4]));
        expect(file.load().document.source == attached, isTrue);
        expect(host.storage.values.containsKey(reference), isTrue);
        await ui.press('record-delete-providers-$id');
        await ui.press('record-delete-confirm-providers-$id');
        await ui.until(
          () => find
              .textContaining('credential associations must be removed first')
              .evaluate()
              .isNotEmpty,
          'deletion guard',
        );
        expect(file.load().document.source == attached, isTrue);
        await panel.tap('Forget association');
        expect(host.storage.values.containsKey(reference), isTrue);
        await panel.tap('Confirm Forget');
        await panel.wait(_empty);
        expect(host.storage.values.containsKey(reference), isFalse);
        expect(
          file.load().document.tableKeys(['credentials']),
          isNot(contains('session')),
        );
        expect(host.providerFile('settings-chat.toml').existsSync(), isTrue);
        expect(peer.revocations, unorderedEquals([3, 4]));
        await ui.press('records-reload-providers');
        await ui.until(
          () => ui.enabled('record-delete-providers-$id'),
          'fresh deletion baseline',
        );
        await ui.press('record-delete-providers-$id');
        await ui.press('record-delete-confirm-providers-$id');
        await ui.until(
          () => ui.key('record-providers-$id').evaluate().isEmpty,
          'record deletion',
        );
        expect(host.providerFile('settings-chat.toml').existsSync(), isFalse);
        expect(peer.refreshCalls, 0);
        expect(peer.badRequests, 0);
      });
    }),
  );

  testWidgets(
    'cancel before and after self-attachment; collapse during protected storage',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      await host.settings.createRecord(
        RecordTypeId(openaiSiwcType),
        ConfigurationRecordId(_saved),
        {'display-name': _name},
      );
      final file = host.providerFile('shared-chat.toml');
      final ordinary = file.readAsStringSync();
      final hostId = File(
        '${host.roots.localStateRoot}/plugins/openai/siwc/host-id',
      );
      // The first explicit status capture is unrestricted. Hold delivery of
      // the second real capture to the initial authorization before it can attach.
      final admission = ProviderReadGate();
      await withSettings(host, tester, (ui) async {
        final panel = _Panel(ui, _saved);
        await ui.expand(_saved);
        await panel.check(_empty);
        try {
          await panel.authorize('Connect account');
          await ui.until(
            () => admission.entered.isCompleted,
            'pre-attachment capture',
          );
          await panel.tap(_cancel);
          await panel.wait('Authorization cancellation requested.');
          // Round-trip to the same backend while its original capture is still
          // held: withdrawal is not an acknowledgement of completed cleanup.
          await panel.check('Authentication is busy. Check again later.');
        } finally {
          admission.release();
        }
        await panel.checkSettled(_empty);
        expect(peer.requests, 0);
        expect(host.storage.calls, isEmpty);
        expect(file.readAsStringSync() == ordinary, isTrue);
        expect(hostId.existsSync(), isFalse);

        // Attachment has now changed ordinary TOML and invoked protected
        // storage. Withdrawing is not a rollback of that completed write.
        final verification = host.storage.verifyNextWrite = ProviderReadGate();
        host.storage.verifyManagedState = 'R';
        try {
          await panel.authorize('Connect account');
          await ui.until(
            () => verification.entered.isCompleted,
            'first protected attachment verification',
          );
          expect(file.readAsStringSync() == ordinary, isFalse);
          expect(peer.browserCalls, 0);
          await ui.expand(_saved); // Actual collapse retires the captured EVC.
          expect(find.text(_cancel), findsNothing);
        } finally {
          verification.release();
        }
        await ui.press('records-reload-providers');
        await ui.until(
          () => ui.enabled('records-add-providers'),
          'fresh saved records',
        );
        await ui.expand(_saved);
        await panel.checkSettled(_empty);
        expect(panel.text('Connect account'), findsOneWidget);
        expect(panel.text(_account), findsNothing);
        final source = file.readAsStringSync();
        expect(
          host.storage.values.keys
              .where((ref) => source.contains(ref.value))
              .length,
          1,
        );
        expect(peer.requests, 0);
        expect(host.requests, isEmpty);
        expect(host.backend.validate, returnsNormally);

        // A new initial registration has an actually stale ordinary baseline
        // when the browser opens. Its exact mounted Cancel must still work.
        await ui.expand(_saved);
        final fresh = await _Panel.create(ui, host);
        await fresh.check(_empty);
        final browser = peer.browserGate = ManagedPeerGate();
        final retired = Completer<void>();
        final detach = host
            .captureSiwc(fresh.id)
            .inference
            .onRetire(retired.complete);
        try {
          await fresh.authorize('Connect account');
          await ui.until(
            () => browser.entered.isCompleted,
            'registration pending after self-attachment',
          );
          expect(ui.enabled('record-edit-providers-${fresh.id}'), isFalse);
          await fresh.tap(_cancel);
          await fresh.wait('Authorization cancellation requested.');
          expect(fresh.text(_check), findsNothing);
          await ui.until(
            () => retired.isCompleted,
            'withdrawn registration settlement',
          );
        } finally {
          browser.release();
          detach();
        }
        await ui.press('records-reload-providers');
        await fresh.checkSettled(_interrupted);
        expect(peer.browserCalls, 1);
        expect(peer.issued, 0);
        expect(peer.badRequests, 0);
      }, captureGates: [ProviderReadGate()..release(), admission]);
    }),
  );

  testWidgets(
    'confirmed Reload before callback and dismissal after exchange fence the original attempt',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      await host.settings.createRecord(
        RecordTypeId(openaiSiwcType),
        ConfigurationRecordId(_saved),
        {'display-name': _name},
      );
      await seedAuthorized(host, _saved);
      await withSettings(host, tester, (ui) async {
        final panel = _Panel(ui, _saved);
        await ui.expand(_saved);
        await panel.check(_plan);
        for (final beforeExchange in [true, false]) {
          final gate = ManagedPeerGate();
          if (beforeExchange) {
            peer.browserGate = gate;
          } else {
            peer.exchangeGate = gate;
          }
          final previous = host.captureSiwc(_saved);
          final retired = Completer<void>();
          final detach = previous.inference.onRetire(retired.complete);
          try {
            if (beforeExchange) {
              await ui.press('record-edit-providers-$_saved');
              await ui.enter(
                'record-input-providers-$_saved-display-name',
                'Unsaved name',
              );
            }
            await panel.authorize('Reconnect account');
            await ui.until(
              () => gate.entered.isCompleted,
              'held ${beforeExchange ? 'browser' : 'exchange'}',
            );
            expect(peer.issued, beforeExchange ? 1 : 2);
            if (beforeExchange) {
              await ui.press('records-reload-providers');
              // Merely opening the dirty-draft dialog does not withdraw it.
              expect(retired.isCompleted, isFalse);
              await ui.press('records-reload-confirm-providers');
              await panel.wait(_check);
              expect(panel.text(_cancel), findsNothing);
              expect(panel.text(_plan), findsNothing);
              expect(find.text('Unsaved name'), findsNothing);
            } else {
              await ui.dismiss();
            }
            // Actual cancellation reaches the retained AOT subscription, even
            // while its network reply remains gated. No new client is involved.
            await ui.until(
              () => retired.isCompleted,
              'withdrawn attempt to retire its captured route',
            );
          } finally {
            gate.release();
            detach();
          }
          if (!beforeExchange) {
            final calls = host.storage.calls.length;
            await ui.open();
            await ui.expand(_saved);
            await panel.wait(_check);
            expect(host.storage.calls.length, calls);
            expect(panel.text(_plan), findsNothing);
          }
          // Registry delivery precedes the backend releasing its record claim.
          // Only issue another explicit check if that actual state is observed.
          await panel.checkSettled(beforeExchange ? _plan : _interrupted);
          expect(peer.refreshCalls, 0);
          if (beforeExchange) await _consume(host.captureSiwc(_saved), peer, 1);
        }
        expect(panel.text(_account), findsNothing);
        expect(panel.text('Reconnect account'), findsNothing);
        expect(peer.requestedConsent, [false, false, false]);
        final before = peer.requests;
        await panel.tap('Recover authentication');
        expect(
          panel.contains('Start a fresh authorization to recover'),
          findsOneWidget,
        );
        expect(peer.requests, before);
        // The recovering exchange succeeds, but the adapter loses the local
        // write acknowledgement. Only an explicit local reconciliation can
        // confirm those credentials; never launch the browser again to repair.
        final recovery = peer.exchangeGate = ManagedPeerGate();
        try {
          await panel.launch();
          await ui.until(
            () => recovery.entered.isCompleted,
            'recovering exchange',
          );
          host.storage.writeFailure = const CredentialFailure(
            CredentialFailureKind.unavailable,
          );
          recovery.release();
          await ui.until(
            () => panel
                .contains('The local credential change was not confirmed.')
                .evaluate()
                .isNotEmpty,
            'unconfirmed protected write',
          );
        } finally {
          recovery.release();
          host.storage.writeFailure = null;
        }
        expect(panel.text(_plan), findsNothing);
        final afterRecovery = peer.requests;
        await panel.check(
          'Local authentication changes need to be reconciled.',
        );
        await panel.tap('Reconcile local state');
        await panel.tap('Confirm reconciliation');
        await panel.wait(_plan);
        expect(peer.requests, afterRecovery);
        await _consume(host.captureSiwc(_saved), peer, 3);
        expect(peer.requestedConsent, [false, false, false, false]);
        await panel.tap('Sign out');
        await panel.tap('Confirm sign-out');
        await panel.wait(_signedOut);
        expect(panel.contains('Review connected apps'), findsWidgets);
        expect(peer.revocations, unorderedEquals([1, 3]));
        expect(panel.text('Forget association'), findsNothing);
        await panel.tap('Forget locally');
        expect(panel.text('Confirm local-only removal'), findsOneWidget);
        final protected = Map.of(host.storage.values);
        await panel.tap('Back');
        expect(mapEquals(protected, host.storage.values), isTrue);
        await panel.tap('Forget locally');
        await panel.tap('Confirm local-only removal');
        await panel.wait(_empty);
        expect(host.storage.values.length, protected.length - 1);
        expect(peer.revocations, unorderedEquals([1, 3]));
        expect(peer.refreshCalls, 0);
        expect(peer.badRequests, 0);
      });
    }),
  );

  testWidgets(
    'a verified sign-in survives actual publication failure and explicit configuration retry',
    (tester) => tester.runAsync(() async {
      final (host, peer) = await setup(stock);
      await withSettings(host, tester, (ui) async {
        final panel = await _Panel.create(ui, host);
        final id = panel.id;
        final old = host.captureSiwc(id), work = host.capture('work');
        final retired = Completer<void>();
        final detach = old.inference.onRetire(() {
          retired.complete();
          throw StateError('Synthetic registration retirement failure.');
        });
        try {
          await panel.check(_empty);
          final verified = ProviderReadGate();
          // The initial unregistered attachment is also a ready write. Arm
          // settlement verification only once the exchange is admitted.
          final exchange = peer.exchangeGate = ManagedPeerGate();
          try {
            await panel.authorize('Connect account');
            await ui.until(
              () => exchange.entered.isCompleted,
              'exchange before publication',
            );
            host.storage.verifyManagedState = 'R';
            host.storage.verifyNextWrite = verified;
            exchange.release();
            await ui.until(
              () => verified.entered.isCompleted,
              'ready state written before route publication',
            );
            expect(retired.isCompleted, isFalse);
          } finally {
            exchange.release();
            verified.release();
          }
          await panel.wait('ChatGPT account connected with plan permission.');
          expect(retired.isCompleted, isTrue);
          expect(panel.contains('Retry application'), findsOneWidget);
          expect(panel.text(_account), findsOneWidget);
          panel.expectRedacted();
          final retry = 'record-apply-retry-providers-$openaiSiwcType-$id';
          expect(ui.enabled(retry), isFalse);
          final durable = Map.of(host.storage.values);
          final traffic = peer.requests;
          await ui.press('records-reload-providers');
          await ui.until(
            () => ui.enabled(retry),
            'current explicit Retry application',
          );
          await ui.press(retry);
          await ui.status(id, 'Applied', type: openaiSiwcType);
          expect(peer.requests, traffic);
          expect(mapEquals(host.storage.values, durable), isTrue);
          work.expectSame(host.capture('work'));
          await _consume(host.captureSiwc(id), peer, 1);
          expect(peer.browserCalls, 1);
          expect(peer.revocations, isEmpty);
          expect(peer.badRequests, 0);
        } finally {
          detach();
        }
      });
    }),
  );

  testWidgets(
    'stock grant refuses sibling reads, sibling changes and undeclared methods',
    (tester) => tester.runAsync(() async {
      // Only substitute the claimant's bytecode. The slot, operation grant,
      // Settings mount, exact backend generation and dispatcher are unmodified.
      final (host, peer) = await setup(await Isolate.run(_compileGrantProbe));
      for (final id in ['selected', 'sibling']) {
        await host.settings.createRecord(
          RecordTypeId(openaiSiwcType),
          ConfigurationRecordId(id),
          {'display-name': id},
        );
      }
      await withSettings(host, tester, (ui) async {
        await ui.expand('selected');
        final proof = find.text(
          'Own read accepted; sibling and undeclared operations denied.',
        );
        await ui.until(() => proof.evaluate().isNotEmpty, 'scoped grant probe');
        final dialog = tester.widget<GlobalSettingsDialog>(
          find.byType(GlobalSettingsDialog),
        );
        await dialog.frontends!.generations.single.close();
        await ui.until(
          () => find
              .text('Credential presentation unavailable.')
              .evaluate()
              .isNotEmpty,
          'retired frontend presentation',
        );
        expect(proof, findsNothing);
        expect(host.backend.validate, returnsNormally);
        expect(host.storage.calls, isEmpty);
        expect(host.requests, isEmpty);
        expect(peer.requests, 0);
        expect(
          File(
            '${host.roots.localStateRoot}/plugins/openai/siwc/host-id',
          ).existsSync(),
          isFalse,
        );
      });
    }),
  );
}

/// Drive only controls inside this exact saved slot. All authentication calls
/// are issued by the compiled widget, never a native test-side auth client.
final class _Panel {
  _Panel(this.ui, this.id);
  final ProviderSettings ui;
  final String id;

  static Future<_Panel> create(
    ProviderSettings ui,
    OpenaiProviderFixture host,
  ) async {
    const name = 'Settings Chat';
    await ui.press('records-add-providers');
    await ui.press('record-type-providers');
    await ui.tap(find.text('ChatGPT').last);
    await ui.enter('record-input-providers-display-name', name);
    expect(find.text(_check, skipOffstage: false), findsNothing);
    expect(find.bySemanticsLabel(_continue), findsNothing);
    await ui.press('record-create-providers');
    await ui.until(
      () => find.widgetWithText(ListTile, name).evaluate().isNotEmpty,
      'new ChatGPT provider',
    );
    final records = await host.settings.loadRecords(
      RecordCollectionId('providers'),
    );
    final id = records.records
        .singleWhere((r) => r.fileName == 'settings-chat.toml')
        .id
        .value;
    await ui.status(id, 'Applied', type: openaiSiwcType);
    await ui.expand(id);
    final panel = _Panel(ui, id);
    await panel.wait(_check);
    return panel;
  }

  Finder inside(Finder matching) => find.descendant(
    of: ui.key('credential-slot-providers-$id-session'),
    matching: matching,
  );
  Finder text(String value) => inside(find.text(value));
  Finder contains(String fragment) => inside(find.textContaining(fragment));
  Future<void> wait(String label) =>
      ui.until(() => text(label).evaluate().isNotEmpty, label);
  Future<void> tap(String label) async {
    await wait(label);
    await ui.tap(text(label));
  }

  Future<void> check(String status) async {
    await tap(_check);
    await wait(status);
  }

  Future<void> checkSettled(String status) async {
    const busy = 'Authentication is busy. Check again later.';
    final clock = Stopwatch()..start();
    do {
      await tap(_check);
      await ui.until(
        () =>
            text(status).evaluate().isNotEmpty ||
            text(busy).evaluate().isNotEmpty,
        'settled status after cancellation',
      );
      if (text(status).evaluate().isNotEmpty) return;
    } while (clock.elapsed < const Duration(seconds: 10));
    fail('Cancelled operation did not release its claim.');
  }

  Future<void> authorize(String intent, {String? consent}) async {
    await tap(intent);
    if (consent != null) expect(contains(consent), findsOneWidget);
    await launch();
  }

  Future<void> launch() async {
    // Offscreen content need not have a semantics node until scrolled into view.
    await ui.tester.ensureVisible(text(_continue));
    await ui.tester.pump();
    await ui.tap(inside(find.bySemanticsLabel(_continue)));
  }

  void expectRedacted() {
    final labels = ui.tester
        .widgetList<Text>(inside(find.byType(Text)))
        .map((t) => t.data)
        .join(' ');
    expectProviderRedacted(labels);
    for (final private in [
      'oaiapp_',
      'subject-example',
      'urn:uuid:',
      'fixture-code-',
      'synthetic-bearer-',
      'synthetic-renewable-',
      '/auth/callback',
      'code_verifier',
      'Synthetic registration retirement failure',
    ]) {
      expect(
        labels.contains(private),
        isFalse,
        reason: 'Private authentication detail escaped into Settings.',
      );
    }
  }
}

Future<void> _consume(
  ConfiguredBinding pair,
  ManagedSiwcPeer peer,
  int set,
) async {
  final models = peer.models.length, responses = peer.responses.length;
  final model = (await pair.catalogClient.listModels()).models.single.modelId;
  expect(model, 'fixture-model');
  final events = await pair.inferenceClient
      .invoke(providerRequest(model))
      .toList();
  expect(events.last.terminal!.settlement, ModelProviderSettlement.completed);
  expect(events.map((e) => e.output?.text).whereType<String>(), ['Hello.']);
  expect(peer.models.skip(models), [set]);
  expect(peer.responses.skip(responses), [set]);
}

List<int> _compileGrantProbe() =>
    (Compiler()
          ..addPlugin(flutterEvalPlugin)
          ..addPlugin(const OwningBackendDeclarations())
          ..entrypoints.add(
            'package:openai_frontend/authentication_status.dart',
          ))
        .compile({
          'openai_frontend': {
            'authentication_status.dart':
                '''
import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:flutter/material.dart';

Future<Widget> buildAuthenticationStatus(String id) async {
  final record = <String, dynamic>{'recordId': id};
  final own = await settleOwningBackendOperation(requestOwningBackend(
    '$chatGptAuthenticationServiceId', '$chatGptAuthenticationServiceReadStatusId',
    <String, dynamic>{'record': record}));
  final sibling = await settleOwningBackendOperation(requestOwningBackend(
    '$chatGptAuthenticationServiceId', '$chatGptAuthenticationServiceReadStatusId',
    <String, dynamic>{'record': <String, dynamic>{'recordId': 'sibling'}}));
  final change = await settleOwningBackendOperation(requestOwningBackend(
    '$chatGptAuthenticationServiceId', '$chatGptAuthenticationServiceChangeId',
    <String, dynamic>{'record': <String, dynamic>{'recordId': 'sibling'}, 'intent': 'signOut'}));
  final other = await settleOwningBackendOperation(requestOwningBackend(
    '$chatGptAuthenticationServiceId', '$chatGptAuthenticationServiceId.undeclared',
    <String, dynamic>{'record': record}));
  if (own[0] == true && sibling[0] == false && change[0] == false && other[0] == false) {
    return Text('Own read accepted; sibling and undeclared operations denied.');
  }
  return Text('Unexpected grant.');
}
''',
          },
        })
        .write();
