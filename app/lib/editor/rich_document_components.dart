import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';

import 'rich_document_markdown.dart';

Map<String, BlockComponentBuilder> richDocumentBuilders() => {
  PageBlockKeys.type: PageBlockComponentBuilder(),
  ParagraphBlockKeys.type: ParagraphBlockComponentBuilder(),
  HeadingBlockKeys.type: HeadingBlockComponentBuilder(),
  BulletedListBlockKeys.type: BulletedListBlockComponentBuilder(),
  NumberedListBlockKeys.type: NumberedListBlockComponentBuilder(),
  QuoteBlockKeys.type: QuoteBlockComponentBuilder(),
  RichDocumentMarkdown.codeBlockType: ParagraphBlockComponentBuilder(
    configuration: BlockComponentConfiguration(
      padding: (_) => const EdgeInsets.all(12),
      textStyle: (_, {textSpan}) => const TextStyle(fontFamily: 'monospace'),
    ),
    showPlaceholder: (_, _) => false,
  ),
};

Widget wrapRichDocumentBlock(
  BuildContext context, {
  required Node node,
  required Widget child,
}) => node.type != RichDocumentMarkdown.codeBlockType
    ? child
    : DecoratedBox(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(4),
        ),
        child: child,
      );

void disposeRichDocumentState(EditorState state) {
  state.dispose();
  // 6.2.0 does not release these owned notifiers in EditorState.dispose.
  state.editableNotifier.dispose();
  state.remoteSelections.dispose();
  state.toggledStyleNotifier.dispose();
}
