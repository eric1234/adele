import 'package:adele_desktop/editor/native_markdown_view.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _copyCode(String code) => IconButton(
  tooltip: 'Copy code',
  onPressed: () => fail('Selection must not activate Copy code'),
  icon: const Icon(Icons.copy),
);

void main() {
  testWidgets(
    'AppFlowy styles and selects nested blocks without active links',
    (tester) async {
      const source =
          '# Heading\n\n**bold** *italic* [link](https://example.org) `inline`\n\n'
          '> quote\n\n```sh\n  **literal**\n```\n\n- outer\n  1. inner';
      final copies = <String>[];
      Widget view(String text) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NativeMarkdownView(
              source: text,
              copySelection: copies.add,
              buildCopyCode: _copyCode,
              fallback: Text(text),
            ),
          ),
        ),
      );
      await tester.pumpWidget(view(source));
      await tester.pump();
      TextSpan span(String text, int offset) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(text, findRichText: true),
        );
        return paragraph.text.getSpanForPosition(TextPosition(offset: offset))!
            as TextSpan;
      }

      const prose = 'bold italic link inline';
      expect(
        span('Heading', 1).style!.fontSize,
        greaterThan(span(prose, 1).style!.fontSize!),
      );
      expect(span(prose, 1).style!.fontWeight, FontWeight.bold);
      expect(span(prose, 6).style!.fontStyle, FontStyle.italic);
      expect(span(prose, 13).style!.decoration, TextDecoration.underline);
      expect(span(prose, 13).recognizer, isNull);
      expect(span(prose, 18).style!.backgroundColor, isNotNull);
      expect(span('  **literal**', 4).style!.fontFamily, 'monospace');
      expect(find.text('sh'), findsOneWidget);
      expect(find.byTooltip('Copy code'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('inner', findRichText: true)).dx,
        greaterThan(
          tester.getTopLeft(find.text('outer', findRichText: true)).dx,
        ),
      );
      final blocks = tester.widgetList<AppFlowyRichText>(
        find.byType(AppFlowyRichText),
      );
      expect(blocks.map((block) => block.node.type), [
        'heading',
        'paragraph',
        'quote',
        'code_block',
        'bulleted_list',
        'numbered_list',
      ]);
      final state = blocks.first.editorState;
      await tester.tap(
        find.text('Heading', findRichText: true),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      expect(copies, ['Heading\n$prose\nquote\n  **literal**\nouter\ninner']);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      const image = 'Before ![image](https://example.org/image.png) after';
      await tester.pumpWidget(view(image));
      expect(state.isDisposed, isTrue);
      expect(find.byType(Image), findsNothing);
      expect(find.text(image), findsOneWidget);
      expect(find.byTooltip('Copy code'), findsNothing);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets('only nonempty code nodes offer their exact text', (
    tester,
  ) async {
    const source =
        '`inline`\n\n```empty\n```\n\n'
        '```Dart-3.1\r\n  first\t \r\n\r\nsecond \r\n\r\n```\r\n\r\n'
        '  ~~~\n  base\n    nested\n\tkeep\n \n  ~~~\n\n'
        '```\n\n\n```';
    final codes = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NativeMarkdownView(
            source: source,
            copySelection: (_) => fail('code is not a selection'),
            buildCopyCode: (code) => IconButton(
              tooltip: 'Copy code',
              onPressed: () => codes.add(code),
              icon: const Icon(Icons.copy),
            ),
            fallback: const Text('unsupported'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('empty'), findsNothing);
    expect(find.text('Dart-3.1'), findsOneWidget);
    final buttons = find.byTooltip('Copy code');
    expect(buttons, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      await tester.tap(buttons.at(i), kind: PointerDeviceKind.mouse);
      await tester.pump();
    }
    expect(codes, [
      '  first\t \n\nsecond \n',
      'base\n  nested\n\tkeep\n',
      '\n',
    ]);
  });

  testWidgets(
    'natural height and cross-block drag beside a live draft',
    (tester) async {
      final draft = NativeRichDocumentEditor(markdown: 'draft');
      addTearDown(draft.dispose);
      final copies = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  NativeMarkdownView(
                    source:
                        '**Build** passed\n\n```dart\n**literal**\nnext\n```\n\nDone',
                    copySelection: copies.add,
                    buildCopyCode: _copyCode,
                    fallback: const Text('unsupported'),
                  ),
                  SizedBox(height: 180, child: draft.buildView()),
                  const SizedBox(height: 900),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final view = find.byType(NativeMarkdownView);
      expect(
        find.descendant(of: view, matching: find.byType(Scrollable)),
        findsNothing,
      );
      final prose = find.text('Build passed', findRichText: true);
      final code = find.text('**literal**\nnext', findRichText: true);
      final end = find.text('Done', findRichText: true);
      expect(
        tester.getBottomLeft(view).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(end).dy),
      );
      final composer = find.descendant(
        of: find.byType(NativeRichDocumentEditorView),
        matching: find.byType(AppFlowyEditor),
      );
      expect(tester.getBottomLeft(view).dy, tester.getTopLeft(composer).dy);
      Offset at(Finder text, int index) {
        final paragraph = tester.renderObject<RenderParagraph>(text);
        return paragraph.localToGlobal(
          paragraph.getOffsetForCaret(TextPosition(offset: index), Rect.zero) +
              const Offset(0, 5),
        );
      }

      final gesture = await tester.startGesture(
        at(prose, 6),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(at(prose, 10));
      await tester.pump();
      final button = find.byTooltip('Copy code');
      expect(
        tester.getBottomRight(button).dy,
        lessThan(tester.getTopRight(code).dy),
      );
      await gesture.moveTo(tester.getCenter(button));
      await tester.pump();
      await gesture.moveTo(at(code, 11));
      await gesture.up();
      await tester.pump();
      final state = tester
          .widget<AppFlowyRichText>(
            find
                .descendant(of: view, matching: find.byType(AppFlowyRichText))
                .first,
          )
          .editorState;
      expect(state.service.keyboardService, isNull);
      expect(state.editable, isFalse);
      expect(
        state.selection,
        Selection(
          start: Position(path: [0], offset: 6),
          end: Position(path: [1], offset: 11),
        ),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(copies, ['passed\n**literal**']);
      await tester.tapAt(
        at(code, 4),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pump();
      await tester.tap(find.text('Copy'));
      await tester.pump();
      expect(copies, ['passed\n**literal**', 'passed\n**literal**']);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(draft.snapshot()['markdown'], 'draft');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(state.isDisposed, isTrue);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );
}
