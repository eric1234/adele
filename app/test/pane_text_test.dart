import 'dart:async';

import 'package:adele_desktop/ui/main_content/pane_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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
