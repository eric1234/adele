import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final policy in ['none', 'standard', 'wrapped']) {
    testWidgets('composition formatting respects $policy shortcut policy', (
      tester,
    ) async {
      final events = switch (policy) {
        'none' => <CharacterShortcutEvent>[],
        'standard' => standardCharacterShortcutEvents,
        _ => [
          formatBackquoteToCode.copyWith(
            handler: (state) => formatBackquoteToCode.handler(state),
          ),
        ],
      };
      final editor = EditorState(
        document: Document(
          root: pageNode(children: [paragraphNode(text: '`x`')]),
        ),
      );
      final focus = FocusNode();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.linux),
            localizationsDelegates: const [
              AppFlowyEditorLocalizations.delegate,
            ],
            home: Scaffold(
              body: AppFlowyEditor(
                editorState: editor,
                focusNode: focus,
                characterShortcutEvents: events,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        focus.requestFocus();
        editor.selection = Selection.collapsed(Position(path: [0], offset: 3));
        await tester.pumpAndSettle();
        final value = TextEditingValue.fromJSON(
          tester.testTextInput.editingState!,
        );
        tester.testTextInput.updateEditingValue(
          value.copyWith(composing: const TextRange(start: 1, end: 4)),
        );
        await tester.idle();
        tester.testTextInput.updateEditingValue(
          value.copyWith(composing: TextRange.empty),
        );
        await tester.idle();
        await tester.pumpAndSettle();
        expect(
          editor.document.root.children.single.delta!.toJson(),
          policy == 'none'
              ? (Delta()..insert('`x`')).toJson()
              : (Delta()..insert('x', attributes: {'code': true})).toJson(),
        );
        expect(
          TextEditingValue.fromJSON(
            tester.testTextInput.editingState!,
          ).composing,
          TextRange.empty,
        );
      } finally {
        focus.unfocus();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        editor.dispose();
        focus.dispose();
        await tester.pump();
      }
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  for (final disabled in [false, true]) {
    testWidgets(
      disabled
          ? 'disabled auto-scroll leaves mouse selection and caret stationary'
          : 'mouse edge drag keeps extending until release',
      (tester) async {
        final text = List.filled(60, 'line of text').join('\n');
        final editor = EditorState(
          document: Document(
            root: pageNode(children: [paragraphNode(text: text)]),
          ),
        );
        // Bound even a regressed zero-duration caret loop within a single pump.
        var ticks = 0;
        const limit = 128;
        editor.addScrollViewScrolledListener(() {
          if (++ticks >= limit) editor.autoScroller?.stopAutoScroll();
        });
        Future<void> frames(int count) async {
          for (var i = 0; i < count; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
        }

        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(platform: TargetPlatform.linux),
              localizationsDelegates: const [
                AppFlowyEditorLocalizations.delegate,
              ],
              home: Scaffold(
                body: SizedBox(
                  height: 220,
                  child: AppFlowyEditor(
                    editorState: editor,
                    disableAutoScroll: disabled,
                    disableKeyboardService: true,
                    editorStyle: const EditorStyle.desktop(
                      padding: EdgeInsets.zero,
                    ),
                  ),
                ),
              ),
            ),
          );
          await frames(2);
          final position = editor.scrollableState!.position;
          final viewport = tester.getRect(find.byType(AppFlowyEditor));
          final start = viewport.centerLeft + const Offset(20, 0);
          final initial = position.pixels;
          final mouse = await tester.startGesture(
            start,
            kind: PointerDeviceKind.mouse,
          );
          await mouse.moveBy(const Offset(0, 20)); // Cross drag slop.
          await mouse.moveTo(Offset(start.dx, viewport.bottom - 2));
          final selected = editor.selection!;
          await frames(8);
          final moving = position.pixels;
          await frames(24); // Hold the pointer still at the edge.
          final held = position.pixels;
          final released = editor.selection!;
          await mouse.up();

          expect(selected.isCollapsed, isFalse);
          expect(released.start, selected.start);
          if (disabled) {
            expect(held, initial);
            expect(released, selected);
          } else {
            expect(moving, greaterThan(initial));
            expect(held, greaterThan(moving));
            expect(released.end.offset, greaterThan(selected.end.offset));
          }
          await frames(2); // An already-started drag tick may finish.
          final stopped = position.pixels;
          expect(stopped, lessThan(position.maxScrollExtent));
          await frames(8);
          expect(position.pixels, stopped);
          expect(editor.selection, released);

          editor.selection = Selection.collapsed(
            Position(path: [0], offset: text.length),
          );
          expect(
            editor.selectionRects().single.top,
            greaterThan(viewport.bottom),
          );
          // A cleared reveal must not act on its former target. When disabled,
          // even a still-current offscreen caret must not move the viewport.
          if (!disabled) editor.selection = null;
          await frames(3);
          expect(position.pixels, stopped);
          expect(ticks, lessThan(limit));
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          editor.dispose();
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final action in ['Ctrl+Home', 'resize', 'upward Shift+click']) {
    testWidgets('virtualized block selection: $action', (tester) async {
      const last = 99;
      final editor = EditorState(
        document: Document(
          root: pageNode(
            children: [
              for (var i = 0; i <= last; i++) paragraphNode(text: 'Block $i'),
            ],
          ),
        ),
      );
      final focus = FocusNode();
      var ticks = 0;
      editor.addScrollViewScrolledListener(() {
        if (++ticks >= 128) editor.autoScroller?.stopAutoScroll();
      });
      Future<void> frames() async {
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
      }

      Finder block(int i) => find.text('Block $i', findRichText: true);
      Rect viewport() => tester.getRect(find.byType(AppFlowyEditor));
      void expectVisible(int i) {
        expect(block(i), findsOneWidget);
        expect(
          viewport().contains(tester.getCenter(block(i))),
          isTrue,
          reason: 'Block $i must be visible',
        );
      }

      Future<void> wheel(double dy) async {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: viewport().center,
            scrollDelta: Offset(0, dy),
          ),
        );
        await frames();
      }

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.linux),
            localizationsDelegates: const [
              AppFlowyEditorLocalizations.delegate,
            ],
            home: Scaffold(
              body: SizedBox(
                height: 220,
                child: AppFlowyEditor(editorState: editor, focusNode: focus),
              ),
            ),
          ),
        );
        await frames();
        expectVisible(0);
        expect(editor.getNodeAtPath([last])!.selectable, isNull);
        if (action == 'Ctrl+Home') {
          focus.requestFocus();
          final end = Selection.collapsed(Position(path: [last], offset: 1));
          editor.selectionService.updateSelection(end);
          await frames();
          expectVisible(last);
          expect(editor.scrollableState!.position.minScrollExtent, lessThan(0));
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.home);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await frames();
          expectVisible(0);
          // Ctrl+Home scrolls without moving the caret.
          expect(editor.selection, end);
        } else {
          await wheel(10000);
          expectVisible(last);
          await tester.tapAt(
            tester.getCenter(block(last)),
            kind: PointerDeviceKind.mouse,
          );
          await frames();
          final end = editor.selection!;
          expect(end.end.path, [last]);
          await wheel(-10000);
          expectVisible(0);
          expect(editor.getNodeAtPath([last])!.selectable, isNull);
          if (action == 'resize') {
            addTearDown(() => tester.binding.setSurfaceSize(null));
            await tester.binding.setSurfaceSize(const Size(680, 480));
            await frames(); // Includes the desktop selection metrics debounce.
            expect(editor.selection, end);
            expectVisible(0);
            expect(editor.getNodeAtPath([last])!.selectable, isNull);
          } else {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.tapAt(
              tester.getCenter(block(1)),
              kind: PointerDeviceKind.mouse,
            );
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await frames();
            expect(editor.selection!.start, end.start);
            expect(editor.selection!.end.path, [1]);
            expectVisible(1);
          }
        }
        expect(ticks, lessThan(128));
      } finally {
        focus.unfocus();
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        editor.dispose();
        focus.dispose();
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('patched AppFlowy mounts, edits through native input, and disposes', (
    tester,
  ) async {
    await AppFlowyEditorLocalizations.load(const Locale('en'));
    final editor = EditorState(
      document: Document(
        root: pageNode(children: [paragraphNode(text: 'Hello')]),
      ),
    );
    final focus = FocusNode();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.linux),
          locale: const Locale('en'),
          localizationsDelegates: const [AppFlowyEditorLocalizations.delegate],
          home: Scaffold(
            body: AppFlowyEditor(editorState: editor, focusNode: focus),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppFlowyEditor), findsOneWidget);
      expect(find.text('Hello', findRichText: true), findsOneWidget);

      // The selection overlay, rather than the paragraph, receives pointer input.
      await tester.tapAt(
        tester.getCenter(find.text('Hello', findRichText: true)),
      );
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      editor.selection = Selection.collapsed(Position(path: [0], offset: 5));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.hasAnyClients, isTrue);

      // Use Flutter's real text-input client route, not an editor transaction.
      // Preserve any upstream IME sentinel in the supplied editing value.
      final input = TextEditingValue.fromJSON(
        tester.testTextInput.editingState!,
      );
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: '${input.text}!',
          selection: TextSelection.collapsed(offset: input.text.length + 1),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        editor.document.root.children.single.delta!.toPlainText(),
        'Hello!',
      );
      expect(find.text('Hello!', findRichText: true), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(
        editor.document.root.children.single.delta!.toPlainText(),
        'Hello',
      );
      expect(find.text('Hello', findRichText: true), findsOneWidget);
    } finally {
      // AppFlowy closes its input client on focus loss, before widget teardown.
      focus.unfocus();
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      editor.dispose();
      focus.dispose();
      await tester.pump();
    }
    expect(editor.isDisposed, isTrue);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(tester.takeException(), isNull);
  });
}
