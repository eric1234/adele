import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../editor/native_markdown_view.dart';

enum _CopyResult {
  copied('Copied'),
  failed('Copy failed. Try again.'),
  unsupported('Cannot copy text containing a NUL character.');

  const _CopyResult(this.label);
  final String label;
}

Future<_CopyResult> _copy(String text) async {
  // The Linux embedder acknowledges a write but stops at the first NUL.
  // Leave the clipboard intact rather than silently copying just a prefix.
  if (text.contains('\u0000')) return _CopyResult.unsupported;
  try {
    await Clipboard.setData(ClipboardData(text: text));
    return _CopyResult.copied;
  } on Object {
    // Platform diagnostics can contain the text being copied.
    return _CopyResult.failed;
  }
}

/// A separate read-only selection scope, not an input client or editor.
class PaneSelectableText extends StatefulWidget {
  const PaneSelectableText({
    super.key,
    required this.text,
    required this.isActive,
    this.markdown = false,
  });

  final String text;
  final bool Function() isActive;
  final bool markdown;

  @override
  State<PaneSelectableText> createState() => _PaneSelectableTextState();
}

class _PaneSelectableTextState extends State<PaneSelectableText> {
  Key _content = UniqueKey();
  String? _selection;
  Widget? _view;

  @override
  void didUpdateWidget(PaneSelectableText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.markdown != oldWidget.markdown) {
      _view = null;
      _content = UniqueKey();
      _selection = null;
    }
  }

  Future<void> _copySelection(String? text) async {
    if (!mounted || !widget.isActive() || text == null) return;
    final content = _content;
    final result = await _copy(text);
    if (result == _CopyResult.copied) return;
    if (!mounted || _content != content || !widget.isActive()) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(result.label)));
  }

  // Preserve the entire selection subtree across unrelated pane updates.
  // Callbacks read the current widget's liveness, not the initial binding.
  @override
  Widget build(BuildContext context) => _view ??= widget.markdown
      ? NativeMarkdownView(
          source: widget.text,
          copySelection: _copySelection,
          buildCopyCode: (code) => PaneCopyButton(
            text: code,
            tooltip: 'Copy code',
            isActive: () => widget.isActive(),
            alwaysVisible: true,
          ),
          fallback: _plainText(),
        )
      : _plainText();

  // Flutter's menu invokes the clipboard directly, not through the overridable
  // keyboard action. Fence both paths even while exit retains the mounted UI.
  Widget _plainText() => Actions(
    actions: {
      CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
        onInvoke: (_) => _copySelection(_selection),
      ),
    },
    child: SelectionArea(
      key: _content,
      onSelectionChanged: (selection) => _selection = selection?.plainText,
      contextMenuBuilder: (context, region) =>
          AdaptiveTextSelectionToolbar.buttonItems(
            anchors: region.contextMenuAnchors,
            buttonItems: [
              for (final item in region.contextMenuButtonItems)
                if (item.type == ContextMenuButtonType.copy)
                  item.copyWith(
                    onPressed: () {
                      if (!region.mounted) return;
                      region.hideToolbar();
                      _copySelection(_selection);
                    },
                  )
                else
                  item,
            ],
          ),
      child: Text(widget.text),
    ),
  );
}

/// Groups a pane's content and actions without adding a traversal stop.
class PaneActionGroup extends StatefulWidget {
  const PaneActionGroup({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  State<PaneActionGroup> createState() => _PaneActionGroupState();
}

class _PaneActionGroupState extends State<PaneActionGroup> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: widget.label,
    child: MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (value) => setState(() => _focused = value),
        child: _ActionVisibility(
          visible: _hovered || _focused,
          child: widget.child,
        ),
      ),
    ),
  );
}

class _ActionVisibility extends InheritedWidget {
  const _ActionVisibility({required this.visible, required super.child});

  final bool visible;

  @override
  bool updateShouldNotify(_ActionVisibility oldWidget) =>
      visible != oldWidget.visible;
}

/// Copies the supplied source independently of any rendered text or selection.
class PaneCopyButton extends StatefulWidget {
  const PaneCopyButton({
    super.key,
    required this.text,
    required this.tooltip,
    required this.isActive,
    this.alwaysVisible = false,
  });

  final String text;
  final String tooltip;
  final bool Function() isActive;
  final bool alwaysVisible;

  @override
  State<PaneCopyButton> createState() => _PaneCopyButtonState();
}

class _PaneCopyButtonState extends State<PaneCopyButton> {
  Timer? _reset;
  _CopyResult? _result;
  int _attempt = 0;

  @override
  void didUpdateWidget(PaneCopyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text) {
      _attempt++;
      _reset?.cancel();
      _result = null;
    }
  }

  Future<void> _copyAll() async {
    if (!mounted || !widget.isActive()) return;
    final attempt = ++_attempt;
    _reset?.cancel();
    if (_result != null) setState(() => _result = null);
    final result = await _copy(widget.text);
    if (!mounted || !widget.isActive() || attempt != _attempt) return;
    setState(() => _result = result);
    _reset = Timer(const Duration(seconds: 2), () {
      setState(() => _result = null);
    });
  }

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, color) = switch (_result) {
      null => (Icons.copy_outlined, colors.onSurfaceVariant),
      _CopyResult.copied => (Icons.check, colors.primary),
      _ => (Icons.error_outline, colors.error),
    };
    final group = context
        .dependOnInheritedWidgetOfExactType<_ActionVisibility>();
    final visible =
        widget.alwaysVisible || _result != null || group?.visible != false;
    return Semantics(
      liveRegion: true,
      child: Opacity(
        opacity: visible ? 1 : 0,
        alwaysIncludeSemantics: true,
        child: IconButton(
          tooltip: _result?.label ?? widget.tooltip,
          onPressed: _copyAll,
          icon: Icon(icon),
          iconSize: 16,
          color: color,
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }
}
