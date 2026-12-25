import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'rich_document_components.dart';
import 'rich_document_markdown.dart';

/// One natural-height, read-only document. The host owns clipboard access and
/// the selectable source fallback. No editor handle or input service is needed.
class NativeMarkdownView extends StatelessWidget {
  const NativeMarkdownView({
    super.key,
    required this.source,
    required this.copySelection,
    required this.buildCopyCode,
    required this.fallback,
  });

  final String source;
  final ValueChanged<String> copySelection;
  final Widget Function(String code) buildCopyCode;
  final Widget fallback;

  @override
  // Scope the source key inside this occurrence: identical siblings must not
  // share state, and replacing source must retire the old selection and menu.
  Widget build(BuildContext context) =>
      _Document(key: ValueKey(source), view: this);
}

class _Document extends StatefulWidget {
  const _Document({super.key, required this.view});
  final NativeMarkdownView view;

  @override
  State<_Document> createState() => _DocumentState();
}

class _DocumentState extends State<_Document> {
  final _focus = FocusNode(debugLabel: 'Markdown selection');
  EditorState? _editor;
  EditorScrollController? _range;

  @override
  void initState() {
    super.initState();
    final Document document;
    try {
      document = RichDocumentMarkdown.forDisplay(widget.view.source);
    } on Object {
      // Untrusted Markdown: even an unexpected parser failure is local to this
      // view. Never display a partial document or expose parser diagnostics.
      return;
    }
    final state = _editor = EditorState(document: document)
      ..editable = false
      ..disableAutoScroll = true
      ..renderer = BlockComponentRenderer(builders: richDocumentBuilders());
    // Selection hit testing needs the visible range. Every block is laid out;
    // this controller isn't attached to a scrollable.
    _range = EditorScrollController(editorState: state, shrinkWrap: true);
  }

  @override
  void dispose() {
    _focus.dispose();
    _range?.dispose();
    if (_editor != null) disposeRichDocumentState(_editor!);
    super.dispose();
  }

  void _selectAll() {
    if (!mounted) return;
    final state = _editor!;
    final last = state.document.last!;
    state.selection = Selection(
      start: Position(path: [0]),
      end: Position(path: last.path, offset: last.delta!.length),
    );
  }

  void _copy() {
    if (!mounted) return;
    final state = _editor!;
    final range = state.selection?.normalized;
    if (range == null || range.isCollapsed) return;
    widget.view.copySelection(state.getTextInSelection(range).join('\n'));
  }

  Widget _menu(
    BuildContext context,
    Offset offset,
    EditorState state,
    VoidCallback close,
  ) {
    // Without AppFlowy's scroll service the menu offset is local to selection.
    final anchor = (context.findRenderObject()! as RenderBox).localToGlobal(
      offset,
    );
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: TextSelectionToolbarAnchors(primaryAnchor: anchor),
      buttonItems: [
        if (state.selection?.isCollapsed == false)
          ContextMenuButtonItem(
            type: ContextMenuButtonType.copy,
            onPressed: () {
              close();
              _copy();
            },
          ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.selectAll,
          onPressed: () {
            close();
            _selectAll();
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = _editor;
    if (state == null) return widget.view.fallback;
    state.editorStyle = EditorStyle.desktop(
      padding: EdgeInsets.zero,
      cursorColor: Colors.transparent,
      textStyleConfiguration: TextStyleConfiguration(
        text: DefaultTextStyle.of(context).style,
      ),
      // Keep block styling but never install the default link recognizer.
      textSpanDecorator: (context, node, index, text, before, after) => after,
    );
    // The full AppFlowyEditor has a finite-size Overlay and a scrolling page.
    // Compose its public block renderer and selection service directly instead.
    return Localizations.override(
      context: context,
      delegates: const [AppFlowyEditorLocalizations.delegate],
      child: MultiProvider(
        providers: [
          Provider.value(value: state),
          Provider.value(value: _range!),
        ],
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyA, control: true):
                _selectAll,
            const SingleActivator(LogicalKeyboardKey.keyA, meta: true):
                _selectAll,
            const SingleActivator(LogicalKeyboardKey.keyC, control: true):
                _copy,
            const SingleActivator(LogicalKeyboardKey.keyC, meta: true): _copy,
          },
          child: Focus(
            focusNode: _focus,
            onFocusChange: (focused) {
              if (!focused) state.selection = null;
            },
            child: Listener(
              onPointerDown: (_) => _focus.requestFocus(),
              child: SelectionServiceWidget(
                key: state.service.selectionServiceKey,
                contextMenuBuilder: _menu,
                child: _blocks(context, state),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _blocks(BuildContext context, EditorState state) {
    // AppFlowy blocks otherwise expand even for one short line. Size the
    // document to its widest block, capped by the host's available width.
    return IntrinsicWidth(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final node in state.document.root.children)
            _block(context, state, node),
        ],
      ),
    );
  }

  Widget _block(BuildContext context, EditorState state, Node node) {
    final body = state.renderer.build(context, node);
    if (node.type != RichDocumentMarkdown.codeBlockType) return body;

    // Only the node participates in document selection. Its delta already
    // accounts for fence indentation, LF normalization and the closing line.
    final code = node.delta!.toPlainText();
    final language = node.attributes['language'] as String?;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: wrapRichDocumentBlock(
        context,
        node: node,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (code.isNotEmpty) _codeHeader(context, code, language),
            body,
          ],
        ),
      ),
    );
  }

  Widget _codeHeader(BuildContext context, String code, String? language) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (language != null)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(
                language,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ),
        widget.view.buildCopyCode(code),
      ],
    );
  }
}
