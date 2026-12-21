import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../data/editor_preferences.dart';

/// 右键菜单中的一项附加操作。
///
/// 菜单项在点击后会自动收起工具栏，再执行 [onPressed]。
class CodeEditorMenuItem {
  const CodeEditorMenuItem({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

/// 带行号的多行文本编辑器，日记和工程文件共用。
///
/// 行号栏会跟随正文滚动；右键（或长按）菜单可切换行号显示，
/// 也可以通过 [contextMenuItems] 追加页面级操作（如字号调整）。
class CodeEditor extends StatefulWidget {
  const CodeEditor({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.style,
    this.onChanged,
    this.hintText,
    this.hintMaxLines = 1,
    this.cursorColor,
    this.padding = const EdgeInsets.fromLTRB(18, 12, 18, 16),
    this.showLineNumbers,
    this.showLineNumbersController,
    this.gutterWidth = 44,
    this.gutterRightPadding = 10,
    this.contextMenuItems = const [],
  });

  final TextEditingController controller;
  final FocusNode focusNode;

  /// 正文样式，行号栏沿用同一字体、字号和行高。
  final TextStyle style;
  final ValueChanged<String>? onChanged;
  final String? hintText;
  final int hintMaxLines;
  final Color? cursorColor;
  final EdgeInsets padding;

  /// 行号初始显示状态。传 null（默认）时读取 [EditorPreferences] 的默认值。
  /// 若同时提供 [showLineNumbersController]，则以控制器为准。
  final bool? showLineNumbers;

  /// 外部控制行号显示的开关，供编辑器 header 上的按钮使用。
  final ValueNotifier<bool>? showLineNumbersController;
  final double gutterWidth;
  final double gutterRightPadding;

  /// 追加到右键菜单末尾的操作。
  final List<CodeEditorMenuItem> contextMenuItems;

  @override
  State<CodeEditor> createState() => _CodeEditorState();
}

class _CodeEditorState extends State<CodeEditor> {
  final ScrollController _editorScroll = ScrollController();
  final ScrollController _gutterScroll = ScrollController();
  late final ValueNotifier<bool> _localLineNumbers;
  ValueNotifier<bool>? _listenedLineNumbers;

  /// 行号开关：优先使用外部控制器，否则用本组件自己的状态。
  ValueNotifier<bool> get _lineNumbers =>
      widget.showLineNumbersController ?? _localLineNumbers;

  bool get _showLineNumbers => _lineNumbers.value;

  void _toggleLineNumbers() {
    final controller = _lineNumbers;
    controller.value = !controller.value;
  }

  @override
  void initState() {
    super.initState();
    _localLineNumbers = ValueNotifier<bool>(
      widget.showLineNumbers ?? EditorPreferences.instance.showLineNumbers,
    );
    _listenedLineNumbers = _lineNumbers;
    _listenedLineNumbers!.addListener(_handleLineNumbersChanged);
    _editorScroll.addListener(_syncGutterScroll);
    widget.controller.addListener(_handleTextChanged);
  }

  void _handleLineNumbersChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(CodeEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleTextChanged);
      widget.controller.addListener(_handleTextChanged);
    }
    if (oldWidget.showLineNumbersController !=
        widget.showLineNumbersController) {
      final next = _lineNumbers;
      if (_listenedLineNumbers != next) {
        _listenedLineNumbers?.removeListener(_handleLineNumbersChanged);
        next.addListener(_handleLineNumbersChanged);
        _listenedLineNumbers = next;
      }
      if (widget.showLineNumbersController == null &&
          widget.showLineNumbers != null) {
        _localLineNumbers.value = widget.showLineNumbers!;
      }
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleTextChanged);
    _listenedLineNumbers?.removeListener(_handleLineNumbersChanged);
    _localLineNumbers.dispose();
    _editorScroll.removeListener(_syncGutterScroll);
    _editorScroll.dispose();
    _gutterScroll.dispose();
    super.dispose();
  }

  void _handleTextChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _syncGutterScroll() {
    if (!_gutterScroll.hasClients) {
      return;
    }
    if (_gutterScroll.offset != _editorScroll.offset) {
      _gutterScroll.jumpTo(_editorScroll.offset);
    }
  }

  int get _lineCount {
    if (widget.controller.text.isEmpty) {
      return 1;
    }
    return '\n'.allMatches(widget.controller.text).length + 1;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final fontSize = widget.style.fontSize ?? AppTextSizes.bodyLarge;
    final lineHeight = widget.style.height ?? 1.65;
    final gutterStyle = widget.style.copyWith(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.45),
    );
    final hintStyle = widget.style.copyWith(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
    );

    return Padding(
      padding: widget.padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_showLineNumbers)
            Container(
              width: widget.gutterWidth,
              padding: EdgeInsets.only(right: widget.gutterRightPadding),
              child: SingleChildScrollView(
                controller: _gutterScroll,
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: List.generate(_lineCount, (index) {
                    return SizedBox(
                      height: fontSize * lineHeight,
                      child: Text(
                        '${index + 1}',
                        textAlign: TextAlign.right,
                        style: gutterStyle,
                      ),
                    );
                  }),
                ),
              ),
            ),
          Expanded(
            child: TextField(
              controller: widget.controller,
              focusNode: widget.focusNode,
              scrollController: _editorScroll,
              expands: true,
              maxLines: null,
              minLines: null,
              textAlignVertical: TextAlignVertical.top,
              keyboardType: TextInputType.multiline,
              contextMenuBuilder: (context, editableTextState) {
                final buttonItems = <ContextMenuButtonItem>[
                  ...editableTextState.contextMenuButtonItems,
                  ContextMenuButtonItem(
                    onPressed: () {
                      editableTextState.hideToolbar();
                      _toggleLineNumbers();
                    },
                    label: _showLineNumbers ? '隐藏行号' : '显示行号',
                  ),
                  for (final item in widget.contextMenuItems)
                    ContextMenuButtonItem(
                      onPressed: () {
                        editableTextState.hideToolbar();
                        item.onPressed();
                      },
                      label: item.label,
                    ),
                ];
                return AdaptiveTextSelectionToolbar.buttonItems(
                  anchors: editableTextState.contextMenuAnchors,
                  buttonItems: buttonItems,
                );
              },
              style: widget.style,
              cursorColor: widget.cursorColor ?? scheme.primary,
              decoration: InputDecoration(
                hintText: widget.hintText,
                hintMaxLines: widget.hintMaxLines,
                filled: false,
                contentPadding: EdgeInsets.zero,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                hintStyle: hintStyle,
              ),
              onChanged: widget.onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

/// 编辑器 header 上的行号开关，与 [CodeEditor] 的右键菜单共用同一个控制器。
class LineNumberToggleButton extends StatelessWidget {
  const LineNumberToggleButton({
    super.key,
    required this.controller,
    this.compact = true,
  });

  final ValueNotifier<bool> controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller,
      builder: (context, showLineNumbers, _) {
        return IconButton(
          onPressed: () => controller.value = !showLineNumbers,
          tooltip: showLineNumbers ? '隐藏行号' : '显示行号',
          icon: Icon(
            showLineNumbers
                ? Icons.format_list_numbered_rounded
                : Icons.format_list_bulleted_rounded,
            size: 18,
          ),
          color: showLineNumbers ? Theme.of(context).colorScheme.primary : null,
          visualDensity: compact ? VisualDensity.compact : null,
          padding: compact ? EdgeInsets.zero : null,
          constraints: compact
              ? const BoxConstraints(minWidth: 28, minHeight: 28)
              : null,
        );
      },
    );
  }
}
