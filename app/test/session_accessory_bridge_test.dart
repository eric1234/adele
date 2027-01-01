import 'dart:io';

import 'package:adele_desktop/frontend/session_accessory_bridge.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart' show $Function;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

const _library = 'package:probe/main.dart';

void main() {
  late Program program;
  setUpAll(() {
    final compiler = Compiler()
      ..addPlugin(const SessionAccessoryDeclarations())
      ..entrypoints.add(_library);
    program = compiler.compile({
      'probe': {
        'main.dart': '''
import 'package:adele_ui/session_accessory_bridge.dart';
bool listen(void Function() listener) => subscribeSessionAccessoryRecordChanges(listener);
void remove(void Function() listener) => unsubscribeSessionAccessoryRecordChanges(listener);
''',
      },
      'adele_ui': {
        'session_accessory_bridge.dart': File(
          '../packages/ui/lib/session_accessory_bridge.dart',
        ).readAsStringSync(),
      },
    });
  });

  late Runtime runtime;
  late SessionAccessoryBridge bridge;
  late VoidCallback change;
  late VoidCallback close;
  late int subscriptions;
  late int cancellations;
  late bool active;
  late bool current;
  late List<String> calls;
  setUp(() {
    subscriptions = cancellations = 0;
    active = current = true;
    calls = [];
    bridge = SessionAccessoryBridge(
      sessionId: 'session',
      validateAccess: () {
        if (!active) throw StateError('Retired');
      },
      onEnd: () {},
      observation: (
        isCurrent: () => current,
        subscribe: (changed, closed) {
          subscriptions++;
          change = changed;
          close = closed;
          return () => cancellations++;
        },
      ),
    );
    addTearDown(bridge.invalidate);
    runtime = Runtime.ofProgram(program)..addPlugin(bridge);
  });
  bool listen($Function listener) =>
      copyStructuredBridgeData(
            runtime.executeLib(_library, 'listen', [listener]),
          )
          as bool;
  void remove($Function listener) =>
      runtime.executeLib(_library, 'remove', [listener]);
  $Function listener(String name, [VoidCallback? during]) =>
      $Function((_, target, args) {
        calls.add(target == null && args.isEmpty ? name : 'unexpected payload');
        during?.call();
        return null;
      });

  testWidgets(
    'one lazy subscription, identity and per-change frame eligibility',
    (tester) async {
      final a = listener('a');
      final b = listener('b');
      final c = listener('c');
      remove(a);
      expect(subscriptions, 0);
      expect(listen(a), isTrue);
      expect(listen(a), isTrue);
      await tester.pump();
      expect(calls, isEmpty);
      change();
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(listen(b), isTrue);
      change();
      change();
      expect(listen(c), isTrue);
      expect(calls, isEmpty);
      await tester.pump();
      expect(calls, ['a', 'b']);
      change();
      remove(b);
      remove(b);
      remove(c);
      expect(listen(c), isTrue);
      await tester.pump();
      expect(calls, ['a', 'b', 'a']);
      expect(subscriptions, 1);
      expect(cancellations, 0);
      change();
      remove(a);
      remove(c);
      remove(c);
      expect(cancellations, 1);
      expect(listen(a), isTrue);
      expect(subscriptions, 2);
      await tester.pump();
      expect(calls, ['a', 'b', 'a']);
      change();
      await tester.pump();
      expect(calls.last, 'a');
      expect(calls, hasLength(4));
    },
  );

  testWidgets(
    'listener mutation fences the current batch and a reentrant event gets another frame',
    (tester) async {
      final b = listener('b');
      late final $Function a;
      a = listener('a', () {
        remove(b);
        listen(b);
        remove(a);
        change();
      });
      listen(a);
      listen(b);
      change();
      await tester.pump();
      expect(calls, ['a']);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(calls, ['a', 'b']);
      expect(subscriptions, 1);
    },
  );

  for (final retirement in [
    'access',
    'owner changed',
    'closed',
    'retained',
    'invalidated',
  ]) {
    testWidgets(
      '$retirement fences remaining listeners and new subscriptions',
      (tester) async {
        final b = listener('b');
        listen(
          listener('a', () {
            switch (retirement) {
              case 'access':
                active = false;
              case 'owner changed':
                current = false;
              case 'closed':
                close();
              case 'retained':
                bridge.retainPresentation();
              case 'invalidated':
                bridge.invalidate();
            }
          }),
        );
        listen(b);
        change();
        await tester.pump();
        expect(calls, ['a']);
        expect(cancellations, 1);
        current = active = true;
        expect(listen(b), isFalse);
        change();
        await tester.pump();
        expect(calls, ['a']);
        expect(subscriptions, 1);
      },
    );
  }
}
