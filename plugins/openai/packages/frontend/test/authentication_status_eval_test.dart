import 'dart:async';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import '../../../../../app/tool/openai_activity_frontend_compiler.dart';

void main() {
  late PreparedFrontend frontend;
  setUpAll(() async {
    final bytes = await compileOpenAiActivityFrontend(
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
      body: frontend.createPresentation(
        key: ValueKey(recordId),
        library: 'package:openai_frontend/authentication_status.dart',
        entrypoint: 'buildAuthenticationStatus',
        arguments: [$String(recordId)],
        createBridge: () => OwningBackendBridge(
          channels: {chatGptAuthenticationServiceId: channel},
          validateBinding: () {},
        ),
      ),
    ),
  );

  testWidgets(
    'explicit check projects only local facts, with one request pending',
    (tester) async {
      final channel = _StatusChannel('selected');
      await tester.pumpWidget(mount('selected', channel));
      expect(channel.calls, 0);
      expect(find.text('On this device'), findsOneWidget);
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
          _status('reauthorizationRequired'),
          ['ChatGPT sign-in is required again.'],
        ),
        (_status('busy'), ['Authentication is busy. Check again later.']),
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
        final callback = tester
            .widget<TextButton>(find.byType(TextButton))
            .onPressed!;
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
        expect(
          tester.widgetList<Text>(find.byType(Text)).map((text) => text.data),
          ['On this device', ...expected, 'Check status'],
        );
        expect(find.byType(TextButton), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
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
}) => {'state': state, 'planAccess': access, 'remoteCleanup': cleanup};

class _StatusChannel implements AdeleRequestChannel {
  _StatusChannel(this.recordId);
  final String recordId;
  int calls = 0;
  late Completer<Object?> pending;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) {
    expect(method, chatGptAuthenticationServiceReadStatusId);
    expect(payload, {
      'record': {'recordId': recordId},
    });
    calls++;
    pending = Completer<Object?>();
    return pending.future;
  }
}
