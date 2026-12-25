import 'dart:async';

import 'package:adele_desktop/ui/main_content/pane_text.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final nul in [true, false]) {
    testWidgets(
      'rendered selection reports ${nul ? 'NUL' : 'clipboard failure'}',
      (tester) async {
        final writes = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              writes.add(call.arguments['text'] as String);
              throw PlatformException(code: 'failure');
            }
            return null;
          },
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: PaneSelectableText(
                text: nul ? '**before**\u0000after' : '**before** after',
                markdown: true,
                isActive: () => true,
              ),
            ),
          ),
        );
        await tester.tap(
          find.byType(PaneSelectableText),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(writes, nul ? isEmpty : ['before after']);
        expect(
          find.text(
            nul
                ? 'Cannot copy text containing a NUL character.'
                : 'Copy failed. Try again.',
          ),
          findsOneWidget,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  testWidgets('code feedback rejects NUL and ignores superseded writes', (
    tester,
  ) async {
    final writes = <String>[];
    final first = Completer<void>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text'] as String);
          if (writes.length == 1) {
            await first.future;
          } else if (writes.length == 2) {
            throw PlatformException(code: 'private');
          }
        }
        return null;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PaneSelectableText(
            text:
                '```\nsame\n```\n\n```\nsame\n```\n\n```\nbefore\u0000after\n```',
            isActive: () => true,
            markdown: true,
          ),
        ),
      ),
    );
    await tester.pump();
    final buttons = find.byType(IconButton);
    String? status(int index) =>
        tester.widget<IconButton>(buttons.at(index)).tooltip;
    expect(buttons, findsNWidgets(3));
    for (final index in [0, 0, 1, 2]) {
      await tester.tap(buttons.at(index));
      await tester.pump();
    }
    first.complete();
    await tester.pump();
    expect(writes, ['same', 'same', 'same']);
    expect(status(0), 'Copy failed. Try again.');
    expect(status(1), 'Copied');
    expect(status(2), 'Cannot copy text containing a NUL character.');
  });

  testWidgets('replacement text cannot inherit selection or copy feedback', (
    tester,
  ) async {
    final writes = <String>[];
    final gate = Completer<void>();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text'] as String);
          await gate.future;
        }
        return null;
      },
    );
    Widget pane(String text) => MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            PaneSelectableText(text: text, isActive: () => true),
            PaneCopyButton(
              text: text,
              tooltip: 'Copy text',
              isActive: () => true,
            ),
          ],
        ),
      ),
    );

    await tester.pumpWidget(pane('first'));
    final area = tester.state<SelectionAreaState>(find.byType(SelectionArea));
    area.selectableRegion.selectAll();
    await tester.tap(find.byTooltip('Copy text'));
    expect(writes, ['first']);
    await tester.pumpWidget(pane('second'));
    gate.complete();
    await tester.pump();
    expect(area.mounted, isFalse);
    expect(find.byTooltip('Copied'), findsNothing);
    await tester.tap(find.byTooltip('Copy text'));
    await tester.pump();
    expect(writes, ['first', 'second']);
    expect(find.byTooltip('Copied'), findsOneWidget);

    // A successful write must not mask an unrepresentable replacement or
    // publish its truncated prefix through the desktop text clipboard.
    await tester.pumpWidget(pane('before\u0000after'));
    await tester.tap(find.byTooltip('Copy text'));
    await tester.pump();
    expect(
      find.byTooltip('Cannot copy text containing a NUL character.'),
      findsOneWidget,
    );
    expect(find.byTooltip('Copied'), findsNothing);
    expect(writes, ['first', 'second']);
  });
}
