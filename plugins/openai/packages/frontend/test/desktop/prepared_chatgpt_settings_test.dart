@Timeout(Duration(minutes: 3))
library;

import 'dart:io';
import 'dart:isolate';

import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/settings/global_settings_dialog.dart';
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
const _plan = 'Signed in. ChatGPT plan use is authorized locally.';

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
    Future<void> Function(ProviderSettings) exercise,
  ) async {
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
    });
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

      // Establish a genuine synthetic session in a previous backend lifetime.
      // Only this trusted setup path has the unrestricted authentication client.
      await host.start();
      final auth = ChatGptAuthenticationServiceClient(
        host.connection.channelFor(
          host.connection.defaultConfigurationContext,
          chatGptAuthenticationServiceId,
        ),
      );
      final established = await auth
          .authorize(
            ChatGptRecord(recordId: _saved),
            ChatGptAuthorizationIntent.initial,
          )
          .single;
      expect(established.outcome, ChatGptOutcome.planAuthorized);
      await host.bootstrap.close();
      final network = peer.requests;
      final savedFile = host.providerFile('original-name.toml');
      final savedText = savedFile.readAsStringSync();
      final reference = host.storage.values.keys.singleWhere(
        (ref) => savedText.contains(ref.value),
      );
      final vault = Map.of(host.storage.values);
      host.storage.clearCalls();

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
          expect(
            inSlot(record, find.bySubtype<ButtonStyleButton>()),
            findsOneWidget,
          );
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
    'stock grant refuses another saved record and a change operation',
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
          'Own read accepted; sibling and change denied.',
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
    <String, dynamic>{'record': record, 'intent': 'signOut'}));
  if (own[0] == true && sibling[0] == false && change[0] == false) {
    return Text('Own read accepted; sibling and change denied.');
  }
  return Text('Unexpected grant.');
}
''',
          },
        })
        .write();
