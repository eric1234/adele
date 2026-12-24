import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/frontend/interpreted_widget.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import '../../../../../app/tool/openai_activity_frontend_compiler.dart';

void main() {
  late PreparedFrontend frontend;
  late Uint8List bytes;
  setUpAll(() async {
    bytes = await compileOpenAiActivityFrontend(
      repositoryRoot: Directory.current.parent.parent.parent.parent,
    );
    final temporary = await Directory.systemTemp.createTemp('openai-status-');
    addTearDown(() => temporary.delete(recursive: true));
    frontend = await PreparedFrontend.load(
      await File('${temporary.path}/frontend.evc').writeAsBytes(bytes),
    );
    addTearDown(frontend.invalidate);
  });

  Widget mount(String recordId, _StatusChannel channel) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: frontend.createPresentation(
          key: ValueKey(recordId),
          library: 'package:openai_frontend/authentication_status.dart',
          entrypoint: 'buildAuthenticationStatus',
          arguments: [$String(recordId)],
          createBridge: () => _CredentialBridge(channel),
        ),
      ),
    ),
  );

  testWidgets(
    'the offline branded button builds with only Flutter primitives',
    (tester) async {
      final bridge = _CredentialBridge(_StatusChannel('unused'));
      addTearDown(bridge.invalidate);
      final rendered = await loadInterpretedWidget(
        bytes: bytes,
        bridge: bridge,
        library: 'package:openai_frontend/chatgpt_button.dart',
        entrypoint: 'continueWithChatGpt',
        arguments: [$Function((_, _, _) => const $null())],
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: rendered.widget)),
      );
      expect(find.bySemanticsLabel('Continue with ChatGPT'), findsOneWidget);
      final mark = tester.widget<Image>(find.byType(Image));
      expect(mark.image, isA<MemoryImage>());
      expect(mark.width, 21);
    },
  );

  testWidgets(
    'explicit check projects only local facts, with one request pending',
    (tester) async {
      final channel = _StatusChannel('selected');
      await tester.pumpWidget(mount('selected', channel));
      expect(channel.calls, 0);
      expect(find.text('On this device'), findsOneWidget);
      expect(find.text('Your account and privacy'), findsOneWidget);
      expect(
        find.textContaining('protected storage on this device'),
        findsOneWidget,
      );
      expect(
        find.textContaining('model requests and their supplied context'),
        findsOneWidget,
      );
      expect(
        find.textContaining('link requests in one live Session'),
        findsOneWidget,
      );
      expect(find.textContaining('may show an account email'), findsOneWidget);
      expect(find.text('Check status'), findsOneWidget);
      const plan = 'Signed in. ChatGPT plan use is authorized locally.';
      const unavailable = 'Local authentication status is unavailable.';
      final cases = <(Object, List<String>)>[
        (_status('notConfigured'), ['No ChatGPT account connected.']),
        (_status('signedOut'), ['Signed out of ChatGPT.']),
        (
          _status('identityOnly'),
          ['Signed in. ChatGPT plan use is not authorized.'],
        ),
        (
          _status('identityOnly', hint: 'someone@example.test'),
          ['Account: someone@example.test'],
        ),
        (_status('identityOnly', hint: 'not-for-display'), [unavailable]),
        (
          _status('identityOnly', hint: 'not-for-display\u202e@example.test'),
          [unavailable],
        ),
        (
          _status('interrupted', hint: 'not-for-display@example.test'),
          [unavailable],
        ),
        (
          _status('planAuthorized', access: 'eligibleRenewable'),
          [
            plan,
            'Local access has not expired. Plan availability and limits have not been checked.',
          ],
        ),
        (
          _status('planAuthorized', access: 'expiredRenewable'),
          [plan, 'Local access has expired. Renewal may be possible.'],
        ),
        (
          _status('planAuthorized', access: 'expired'),
          [plan, 'Local access has expired. Sign-in is required again.'],
        ),
        (
          _status('interrupted'),
          ['Authentication was interrupted. Recovery is required.'],
        ),
        (
          _status('reconciliationRequired'),
          ['Local authentication changes need to be reconciled.'],
        ),
        (
          _status('missingLocally'),
          ['ChatGPT credentials are missing from this device.'],
        ),
        (
          _status('invalidStoredState'),
          ['Stored ChatGPT authentication is invalid.'],
        ),
        (
          _status('storageUnavailable'),
          ['Protected credential storage is unavailable on this device.'],
        ),
        (
          _status('reauthorizationRequired'),
          ['ChatGPT sign-in is required again.'],
        ),
        (_status('busy'), ['Authentication is busy. Check again later.']),
        (
          _status('captureCapacity'),
          ['Too many credential checks are in progress. Check again later.'],
        ),
        (
          _status('staleConfiguration'),
          ['The saved provider has changed. Reload Settings to check again.'],
        ),
        (
          _status('signedOut', cleanup: 'unconfirmed'),
          [
            'Signed out of ChatGPT.',
            'Earlier access may still be active. Review connected apps in ChatGPT Settings.',
          ],
        ),
        (_status('unavailable'), [unavailable]),
        (_status('planAuthorized'), [unavailable]),
        (_status('private-diagnostic'), [unavailable]),
        (
          {..._status('signedOut'), 'private-field': 'not-for-display'},
          [unavailable],
        ),
        (StateError('private transport failure'), [unavailable]),
      ];
      for (final (result, expected) in cases) {
        final before = channel.calls;
        final callback = _pressed(tester, 'Check status');
        // A second click can arrive before Flutter rebuilds the pending view.
        callback();
        callback();
        await tester.pump();
        expect(channel.calls, before + 1);
        expect(find.text('Checking local status...'), findsOneWidget);
        expect(find.byType(TextButton), findsNothing);
        if (result is StateError) {
          channel.pending.completeError(result);
        } else {
          channel.pending.complete(result);
        }
        await tester.pumpAndSettle();
        for (final line in expected) {
          expect(find.text(line), findsOneWidget);
        }
        expect(find.text('Check status'), findsOneWidget);
        expect(find.textContaining('not-for-display'), findsNothing);
        expect(find.textContaining('private'), findsNothing);
        expect(find.byType(TextField), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'each browser launch needs current intent-specific consent; authorization and publication are independent',
    (tester) async {
      final channel = _StatusChannel('account');
      await tester.pumpWidget(mount('account', channel));
      await _check(tester, channel, _status('notConfigured'));
      await _tap(tester, 'Connect account');
      expect(find.textContaining('Create a registration'), findsOneWidget);
      final abandoned = _pressed(tester, 'Continue with ChatGPT');
      await _tap(tester, 'Back');
      await _tap(tester, 'Connect account');
      abandoned();
      expect(channel.intents, isEmpty);
      final launch = _pressed(tester, 'Continue with ChatGPT');
      expect(find.bySemanticsLabel('Continue with ChatGPT'), findsOneWidget);
      final mark = tester.widget<Image>(find.byType(Image));
      expect(mark.image, isA<MemoryImage>());
      expect(mark.width, 21);
      launch();
      launch();
      await tester.pump();
      expect(channel.intents, ['initial']);
      expect(
        find.text('Continue in your browser to authorize ADELE.'),
        findsOneWidget,
      );
      expect(find.text('Check status'), findsNothing);
      final oldCancel = _pressed(tester, 'Cancel authorization');
      await channel.complete(
        tester,
        _result(
          'identityOnly',
          'applied',
          _status('identityOnly', hint: 'person@example.test'),
        ),
      );
      expect(find.text('Account: person@example.test'), findsOneWidget);
      expect(find.textContaining('cannot run model requests'), findsOneWidget);
      await _tap(tester, 'Enable plan access');
      expect(
        find.textContaining('Ask OpenAI for plan permission'),
        findsOneWidget,
      );
      await _tap(tester, 'Continue with ChatGPT');
      oldCancel();
      expect(channel.intents, ['initial', 'enablePlan']);
      await channel.complete(
        tester,
        _result('denied', 'notAttempted', _status('identityOnly')),
      );
      expect(find.textContaining('did not grant'), findsOneWidget);
      expect(find.textContaining('cannot run model requests'), findsOneWidget);
      await _tap(tester, 'Reconnect account');
      expect(
        find.textContaining("Reuse this provider's registration"),
        findsOneWidget,
      );
      await _tap(tester, 'Continue with ChatGPT');
      expect(channel.intents.last, 'reconnect');
      await channel.complete(
        tester,
        _result(
          'planAuthorized',
          'capacity',
          _status('planAuthorized', access: 'eligible'),
        ),
      );
      expect(
        find.text('ChatGPT account connected with plan permission.'),
        findsOneWidget,
      );
      expect(find.textContaining('Retry application'), findsOneWidget);
      expect(
        find.textContaining('limits have not been checked'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'withdraw only the selected stream, hide diagnostics, fence obsolete confirmations',
    (tester) async {
      final channel = _StatusChannel('account');
      await tester.pumpWidget(mount('account', channel));
      await _check(tester, channel, _status('interrupted'));
      await _tap(tester, 'Recover authentication');
      expect(
        find.textContaining('Start a fresh authorization to recover'),
        findsOneWidget,
      );
      await _tap(tester, 'Continue with ChatGPT');
      expect(channel.intents, ['recover']);
      await _tap(tester, 'Cancel authorization');
      expect(channel.withdrawals, 1);
      expect(
        find.text('Authorization cancellation requested.'),
        findsOneWidget,
      );
      expect(find.textContaining('may already have occurred'), findsOneWidget);
      expect(find.text('Recover authentication'), findsNothing);
      await _check(tester, channel, _status('signedOut'));
      await _tap(tester, 'Reconnect account');
      final consent = _pressed(tester, 'Continue with ChatGPT');
      channel.current = false;
      consent();
      expect(channel.intents, ['recover']);
      channel.current = true;
      await _tap(tester, 'Continue with ChatGPT');
      channel.browser.addError(StateError('private-transport-diagnostic'));
      await tester.pumpAndSettle();
      expect(find.textContaining('could not be confirmed'), findsOneWidget);
      expect(find.textContaining('private-'), findsNothing);
      await _check(tester, channel, _status('signedOut'));
      await _tap(tester, 'Reconnect account');
      await _tap(tester, 'Continue with ChatGPT');
      final old = channel.withdrawals;
      await tester.pumpWidget(mount('other', _StatusChannel('other')));
      expect(channel.withdrawals, old + 1);
      expect(find.text('Your account and privacy'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ignore malformed, empty and multiple terminal responses without exposing data',
    (tester) async {
      final channel = _StatusChannel('account');
      await tester.pumpWidget(mount('account', channel));
      for (final items in [
        <Object?>[],
        <Object?>[
          {'private-data': 'provider-response'},
        ],
        List<Object?>.filled(
          2,
          _result(
            'planAuthorized',
            'applied',
            _status('planAuthorized', access: 'eligible'),
          ),
        ),
      ]) {
        await _check(tester, channel, _status('notConfigured'));
        await _tap(tester, 'Connect account');
        await _tap(tester, 'Continue with ChatGPT');
        for (final item in items) {
          channel.browser.add(item);
        }
        await channel.browser.close();
        await tester.pumpAndSettle();
        expect(find.textContaining('final result is unknown'), findsOneWidget);
        expect(find.textContaining('private-data'), findsNothing);
        expect(find.textContaining('provider-response'), findsNothing);
        expect(
          find.textContaining('connected with plan permission'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'only applicable recovery and removal controls; confirmed local changes survive failed publication',
    (tester) async {
      final channel = _StatusChannel('account');
      await tester.pumpWidget(mount('account', channel));
      for (final (
            state,
            cleanup,
            action,
            confirm,
            intent,
            outcome,
            publication,
            message,
          )
          in [
            (
              'identityOnly',
              'noneKnown',
              'Sign out',
              'Confirm sign-out',
              'signOut',
              'signedOutRevoked',
              'unavailable',
              'confirmed revocation',
            ),
            (
              'planAuthorized',
              'noneKnown',
              'Sign out',
              'Confirm sign-out',
              'signOut',
              'signedOutNoRefreshToken',
              'applied',
              'no renewable token to revoke',
            ),
            (
              'interrupted',
              'notObserved',
              'Recover sign-out',
              'Confirm recovery sign-out',
              'recoverSignOut',
              'signedOutUnconfirmed',
              'applied',
              'Remote revocation was not confirmed',
            ),
            (
              'reconciliationRequired',
              'notObserved',
              'Reconcile local state',
              'Confirm reconciliation',
              'reconcile',
              'reconciled',
              'applied',
              'No new sign-in was started',
            ),
            (
              'signedOut',
              'noneKnown',
              'Forget association',
              'Confirm Forget',
              'forget',
              'forgotten',
              'unconfirmed',
              'provider record was not deleted',
            ),
            (
              'signedOut',
              'unconfirmed',
              'Forget locally',
              'Confirm local-only removal',
              'forgetLocal',
              'forgottenLocally',
              'capacity',
              'Remote disconnection is not confirmed',
            ),
            (
              'invalidStoredState',
              'notObserved',
              'Forget locally',
              'Confirm local-only removal',
              'forgetLocal',
              'settlementUnconfirmed',
              'notAttempted',
              'local credential change was not confirmed',
            ),
          ]) {
        await _check(
          tester,
          channel,
          _status(
            state,
            cleanup: cleanup,
            access: state == 'planAuthorized' ? 'eligible' : 'notApplicable',
          ),
        );
        if (state == 'identityOnly' || state == 'planAuthorized') {
          expect(find.textContaining('Forget'), findsNothing);
        }
        final before = channel.intents.length;
        await _tap(tester, action);
        expect(channel.intents, hasLength(before));
        if (intent == 'forgetLocal') {
          expect(
            find.textContaining('Remote disconnection cannot be established'),
            findsOneWidget,
          );
        }
        final removed = _pressed(tester, confirm);
        await _tap(tester, 'Back');
        removed();
        expect(channel.intents, hasLength(before));
        await _tap(tester, action);
        await _tap(tester, confirm);
        expect(channel.intents.last, intent);
        channel.pending.complete(_result(outcome, publication, null));
        await tester.pumpAndSettle();
        expect(find.textContaining(message), findsOneWidget);
        if (publication == 'unconfirmed') {
          expect(find.textContaining('Restart ADELE'), findsOneWidget);
        }
        if (publication == 'capacity' || publication == 'unavailable') {
          expect(find.textContaining('Retry application'), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'a late reply and old callback cannot update a different record',
    (tester) async {
      final old = _StatusChannel('old');
      final current = _StatusChannel('current');
      await tester.pumpWidget(mount('old', old));
      final callback = tester
          .widget<TextButton>(find.byType(TextButton))
          .onPressed!;
      callback();
      await tester.pump();
      await tester.pumpWidget(mount('current', current));
      expect(current.calls, 0);
      await tester.tap(find.text('Check status'));
      await tester.pump();
      current.pending.complete(_status('signedOut'));
      await tester.pumpAndSettle();
      old.pending.complete(_status('identityOnly'));
      await tester.pumpAndSettle();
      callback();
      await tester.pump();
      expect(old.calls, 1);
      expect(current.calls, 1);
      expect(find.text('Signed out of ChatGPT.'), findsOneWidget);
      expect(find.textContaining('not authorized'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

Map<String, Object?> _status(
  String state, {
  String access = 'notApplicable',
  String cleanup = 'notObserved',
  String? hint,
}) => {
  'state': state,
  'planAccess': access,
  'remoteCleanup': cleanup,
  'accountHint': hint,
};

Map<String, Object?> _result(
  String outcome,
  String publication,
  Map<String, Object?>? status,
) => {'outcome': outcome, 'publication': publication, 'status': status};

VoidCallback _pressed(WidgetTester tester, String label) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, label))
    .onPressed!;

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.ensureVisible(find.text(label));
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _check(
  WidgetTester tester,
  _StatusChannel channel,
  Map<String, Object?> status,
) async {
  await _tap(tester, 'Check status');
  channel.pending.complete(status);
  await tester.pumpAndSettle();
}

class _CredentialBridge extends OwningBackendDeclarations
    implements PreparedFrontendBridge {
  _CredentialBridge(this.channel)
    : owning = OwningBackendBridge(
        channels: {chatGptAuthenticationServiceId: channel},
        validateBinding: () {},
      );
  final _StatusChannel channel;
  final OwningBackendBridge owning;
  @override
  void configureForRuntime(Runtime runtime) {
    owning.configureForRuntime(runtime);
    runtime.registerBridgeFunc(
      'package:adele_ui/owning_backend_bridge.dart',
      'canAdmitCredentialPresentationOperation',
      (_, _, _) => $bool(channel.current),
    );
  }

  @override
  void invalidate() => owning.invalidate();
}

class _StatusChannel implements AdeleStreamChannel {
  _StatusChannel(this.recordId);
  final String recordId;
  int calls = 0;
  int withdrawals = 0;
  bool current = true;
  final intents = <String>[];
  late StreamController<Object?> browser;
  late Completer<Object?> pending;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) {
    expect(
      method,
      isIn([
        chatGptAuthenticationServiceReadStatusId,
        chatGptAuthenticationServiceChangeId,
      ]),
    );
    final change = method == chatGptAuthenticationServiceChangeId;
    expect(payload, {
      'record': {'recordId': recordId},
      if (change) 'intent': isA<String>(),
    });
    if (change) intents.add(payload['intent']! as String);
    calls++;
    pending = Completer<Object?>();
    return pending.future;
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) {
    expect(method, chatGptAuthenticationServiceAuthorizeId);
    expect(payload, {
      'record': {'recordId': recordId},
      'intent': isA<String>(),
    });
    intents.add(payload['intent']! as String);
    browser = StreamController<Object?>(
      onCancel: () {
        withdrawals++;
      },
    );
    return browser.stream;
  }

  Future<void> complete(WidgetTester tester, Object? value) async {
    browser.add(value);
    await browser.close();
    await tester.pumpAndSettle();
  }
}
