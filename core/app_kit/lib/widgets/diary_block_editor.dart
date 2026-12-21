import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../core/editor_context_menu_registry.dart';
import '../data/diary_jsonc.dart';
import '../data/diary_segment_markdown.dart';
import 'segment_chips.dart';

/// 块编辑器的外部控制接口。
///
/// 父页面通过它拿到当前活动的文本块，用于右键菜单等需要选区的操作；
/// 不再依赖 GlobalKey 和可能已经销毁的 [TextEditingController]。
class DiaryBlockEditorController {
  DiaryBlockEditorState? _state;

  void _attach(DiaryBlockEditorState state) {
    _state = state;
  }

  void _detach(DiaryBlockEditorState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }

  /// 当前活动文本块的 controller；没有焦点时回退到第一个文本块。
  TextEditingController? get activeController => _state?.activeController;

  /// 在当前文本块光标处插入 JSON 块；有选区时把选中文字作为初始内容。
  DiaryJsonBlock? insertJsonBlock() => _state?.insertJsonBlock();
}

/// 页面注入的右键菜单项，声明自己依赖的场景。
///
/// 与 [EditorContextMenuEntry] 配套：页面把注册表条目（或自己的操作）包装成
/// 该类型传给编辑器；编辑器按"当前文本块是否有选区"过滤，并触发时把选中
/// 文字传给 [onPressed]（无选区时传空字符串）。
class DiaryEditorMenuEntry {
  const DiaryEditorMenuEntry({
    required this.label,
    required this.onPressed,
    this.visibility = EditorContextMenuVisibility.always,
  });

  final String label;
  final EditorContextMenuVisibility visibility;
  final void Function(String selectedText) onPressed;
}

/// 简化版块编辑器：把日记正文拆成文本块、JSON 块与遗留 segment 块。
///
/// - 文本块：普通 TextField，承担全部文字编辑。
/// - JSON 块：可整块折叠的代码块，等宽编辑 + JSONC 实时校验。
/// - segment 块：旧格式兼容，仅用于显示与迁移前兜底；默认渲染为只读标题行
///   （状态图标 + 标题 + 进展数），点击后通过 [DiaryBlockEditor.onOpenSegment]
///   交给页面在弹窗中编辑；右键卡片可通过
///   [DiaryBlockEditor.onCancelSegment] 降级回普通正文。新页模型不再创建内联
///   segment 块。
///
/// segment 的标记行只由序列化逻辑写入，编辑器永远不会把标记暴露给用户，
/// 因此正文结构不会被手误破坏。组件内部维护块状态，通过 [onChanged]
/// 输出序列化后的 Markdown；外部内容变化时传入新的 [initialText] 即可
/// 整体重建。
class DiaryBlockEditor extends StatefulWidget {
  const DiaryBlockEditor({
    super.key,
    required this.controller,
    required this.initialText,
    required this.onChanged,
    required this.onOpenSegment,
    required this.style,
    this.hintText,
    this.contextMenuItems = const [],
    this.onOpenTopic,
    this.onCancelSegment,
  });

  final DiaryBlockEditorController controller;
  final String initialText;
  final ValueChanged<String> onChanged;
  final ValueChanged<DiarySegmentBlock> onOpenSegment;
  final TextStyle style;
  final String? hintText;
  final List<DiaryEditorMenuEntry> contextMenuItems;

  /// 卡片右键「取消 Segment」回调；不传时不显示该菜单。
  final ValueChanged<DiarySegmentBlock>? onCancelSegment;

  /// 点击话题卡片标题时回调话题 id，由页面打开话题详情。
  final ValueChanged<String>? onOpenTopic;

  @override
  State<DiaryBlockEditor> createState() => DiaryBlockEditorState();
}

class DiaryBlockEditorState extends State<DiaryBlockEditor> {
  final List<_BlockState> _blocks = [];
  _BlockState? _activeState;
  String _lastEmittedText = '';

  @override
  void initState() {
    super.initState();
    widget.controller._attach(this);
    _rebuildFromText(widget.initialText);
  }

  @override
  void didUpdateWidget(covariant DiaryBlockEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller._detach(this);
      widget.controller._attach(this);
    }
    // 只有外部传入的内容和我们最后一次输出的内容不同才重建，避免自己
    // 触发的 onChanged 把编辑器重建掉（丢失焦点/光标）。
    if (widget.initialText != oldWidget.initialText &&
        widget.initialText != _lastEmittedText) {
      _rebuildFromText(widget.initialText);
    }
  }

  @override
  void dispose() {
    widget.controller._detach(this);
    _disposeAllBlocks();
    super.dispose();
  }

  void _disposeAllBlocks() {
    for (final state in _blocks) {
      state.dispose();
    }
    _blocks.clear();
    _activeState = null;
  }

  void _rebuildFromText(String text) {
    _disposeAllBlocks();
    final parsed = DiarySegmentMarkdown.splitBlocks(text);
    for (final block in parsed) {
      _blocks.add(_createBlockState(block));
    }
    if (_blocks.isEmpty) {
      _blocks.add(_createBlockState(DiaryTextBlock('')));
    }
    _ensureTrailingTextBlock();
    _lastEmittedText = text;
  }

  /// 保证最后一个 segment 之后始终有一个可编辑的文本块，否则光标无处可
  /// 放，用户会以为编辑器卡死。这个补位块为空时不会写入正文。
  void _ensureTrailingTextBlock() {
    if (_blocks.isEmpty || _blocks.last.block is DiaryTextBlock) {
      return;
    }
    _blocks.add(_createBlockState(DiaryTextBlock(''), placeholder: true));
  }

  _BlockState _createBlockState(DiaryBlock block, {bool placeholder = false}) {
    if (block is DiaryJsonBlock) {
      final controller = TextEditingController(text: block.code);
      final state = _BlockState(
        block: block,
        controller: controller,
        focusNode: FocusNode(),
      );
      state.jsonError = validateDiaryJsonc(block.code);
      controller.addListener(() => _handleBodyChanged(state));
      return state;
    }
    if (block is! DiaryTextBlock) {
      return _BlockState(block: block, placeholder: placeholder);
    }
    final controller = TextEditingController(text: block.text);
    final focusNode = FocusNode();
    final state = _BlockState(
      block: block,
      controller: controller,
      focusNode: focusNode,
      placeholder: placeholder,
    );

    controller.addListener(() => _handleBodyChanged(state));
    focusNode.addListener(() {
      if (focusNode.hasFocus) {
        _activeState = state;
      }
    });
    return state;
  }

  void _handleBodyChanged(_BlockState state) {
    final value = state.controller?.text ?? '';
    final block = state.block;
    if (block is DiaryTextBlock) {
      if (block.text == value) {
        return;
      }
      block.text = value;
      _emitChange();
    } else if (block is DiaryJsonBlock) {
      if (block.code == value) {
        return;
      }
      block.code = value;
      _emitChange();
      _scheduleJsonValidation(state);
    }
  }

  /// 输入停顿后再校验，避免逐键触发 setState 打断输入。
  void _scheduleJsonValidation(_BlockState state) {
    state.validateTimer?.cancel();
    state.validateTimer = Timer(const Duration(milliseconds: 300), () {
      final block = state.block;
      if (!mounted || block is! DiaryJsonBlock) {
        return;
      }
      setState(() => state.jsonError = validateDiaryJsonc(block.code));
    });
  }

  void _emitChange() {
    final serialized = _serialize();
    _lastEmittedText = serialized;
    widget.onChanged(serialized);
  }

  String _serialize() {
    final blocks = <DiaryBlock>[];
    for (final state in _blocks) {
      final block = state.block;
      // 补位文本块为空时不写入正文，避免只读场景多出空行。
      if (state.placeholder && block is DiaryTextBlock && block.text.isEmpty) {
        continue;
      }
      blocks.add(block);
    }
    return DiarySegmentMarkdown.joinBlocks(blocks);
  }

  _BlockState? get _effectiveActiveTextState {
    final active = _activeState;
    if (active != null && active.block is DiaryTextBlock) {
      return active;
    }
    for (final state in _blocks) {
      if (state.block is DiaryTextBlock) {
        return state;
      }
    }
    return null;
  }

  TextEditingController? get activeController =>
      _effectiveActiveTextState?.controller;

  FocusNode? get activeFocusNode => _effectiveActiveTextState?.focusNode;

  /// 在当前文本块光标处插入 JSON 块；有选区时把选中文字作为初始内容。
  /// 没有文本块时追加到末尾。
  DiaryJsonBlock insertJsonBlock() {
    final target = _effectiveActiveTextState;
    var index = _blocks.length;
    var initialCode = '';
    var after = '';
    if (target != null) {
      final controller = target.controller!;
      final text = controller.text;
      final selection = controller.selection;
      final start = selection.isValid
          ? selection.start.clamp(0, text.length)
          : text.length;
      final end = selection.isValid
          ? selection.end.clamp(start, text.length)
          : text.length;
      initialCode = text.substring(start, end).trim();
      final before = text.substring(0, start);
      after = text.substring(end);
      index = _blocks.indexOf(target);
      if (index < 0) {
        index = _blocks.length;
      } else {
        _blocks.removeAt(index);
        if (identical(_activeState, target)) {
          _activeState = null;
        }
        target.dispose();
        if (before.isNotEmpty) {
          _blocks.insert(index, _createBlockState(DiaryTextBlock(before)));
          index++;
        }
      }
    }
    final block = DiaryJsonBlock(initialCode);
    final jsonState = _createBlockState(block);
    _blocks.insert(index, jsonState);
    if (after.isNotEmpty) {
      _blocks.insert(index + 1, _createBlockState(DiaryTextBlock(after)));
    }
    _ensureTrailingTextBlock();
    setState(() {});
    _emitChange();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        jsonState.focusNode?.requestFocus();
      }
    });
    return block;
  }

  String get text => _serialize();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = widget.hintText != null && _serialize().trim().isEmpty
        ? widget.hintText
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final state in _blocks)
              if (state.block is DiaryTextBlock)
                _buildTextBlock(
                  state,
                  scheme,
                  hint: identical(state, _blocks.first) ? hint : null,
                )
              else if (state.block is DiaryJsonBlock)
                _buildJsonBlock(state, scheme)
              else
                _buildSegmentRow(state, scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildTextBlock(
    _BlockState state,
    ColorScheme scheme, {
    String? hint,
  }) {
    return TextField(
      key: ObjectKey(state),
      controller: state.controller,
      focusNode: state.focusNode,
      scrollPhysics: const NeverScrollableScrollPhysics(),
      expands: false,
      maxLines: null,
      minLines: 1,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      contextMenuBuilder: _buildContextMenu,
      style: widget.style,
      cursorColor: scheme.primary,
      decoration: InputDecoration(
        hintText: hint,
        filled: false,
        contentPadding: EdgeInsets.zero,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        hintStyle: widget.style.copyWith(
          color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
        ),
      ),
    );
  }

  /// JSON 块：摘要行常驻，点击整块折叠/展开；展开时等宽编辑 + 错误提示条。
  Widget _buildJsonBlock(_BlockState state, ColorScheme scheme) {
    final block = state.block as DiaryJsonBlock;
    final error = state.jsonError;
    final collapsed = state.collapsed;
    final lineCount = block.code.isEmpty ? 0 : block.code.split('\n').length;
    final statusText = switch (error) {
      _ when block.code.trim().isEmpty => '空块',
      DiaryJsoncError() => '第 ${error.line} 行有误',
      null => '校验通过',
    };
    final statusColor = error != null
        ? scheme.error
        : scheme.onSurfaceVariant.withValues(alpha: 0.7);

    return Padding(
      key: ObjectKey(state),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(10),
                bottom: collapsed ? const Radius.circular(10) : Radius.zero,
              ),
              onTap: () => setState(() => state.collapsed = !collapsed),
              onSecondaryTapUp: (details) => unawaited(
                _showJsonContextMenu(context, state, details.globalPosition),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.data_object_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'JSON',
                      style: widget.style.copyWith(
                        fontWeight: FontWeight.w600,
                        fontSize:
                            (widget.style.fontSize ?? AppTextSizes.bodyLarge) -
                            1,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$lineCount 行 · $statusText',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: statusColor,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: '删除 JSON 块',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      onPressed: () => unawaited(_deleteJsonBlock(state)),
                    ),
                    Icon(
                      collapsed
                          ? Icons.chevron_right_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ],
                ),
              ),
            ),
            if (!collapsed) ...[
              Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
              TextField(
                controller: state.controller,
                focusNode: state.focusNode,
                scrollPhysics: const NeverScrollableScrollPhysics(),
                maxLines: null,
                minLines: 3,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                contextMenuBuilder: _buildJsonContextMenu,
                style: widget.style.copyWith(height: 1.5),
                cursorColor: scheme.primary,
                decoration: const InputDecoration(
                  hintText: '{\n  // 支持注释与尾逗号\n}',
                  filled: false,
                  contentPadding: EdgeInsets.fromLTRB(12, 8, 12, 8),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Text(
                    '第 ${error.line} 行：${error.message}',
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      color: scheme.error,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// JSON 卡片头部右键菜单：折叠状态下也能直接格式化。
  Future<void> _showJsonContextMenu(
    BuildContext context,
    _BlockState state,
    Offset globalPosition,
  ) async {
    if (state.block is! DiaryJsonBlock) {
      return;
    }
    final overlay = Navigator.of(context).overlay?.context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem<String>(
          value: 'format',
          height: 36,
          child: Row(
            children: [
              Icon(Icons.format_align_left_rounded, size: 17),
              SizedBox(width: AppSpacing.sm),
              Text('格式化 JSON'),
            ],
          ),
        ),
      ],
    );
    if (!mounted || selected != 'format') {
      return;
    }
    _formatJsonBlock(state);
  }

  /// 用两空格缩进重排当前 JSON 块，注释与尾逗号按 JSONC 规则保留。
  void _formatJsonBlock(_BlockState state) {
    final controller = state.controller;
    if (controller == null || state.block is! DiaryJsonBlock) {
      return;
    }
    final formatted = formatDiaryJsonc(controller.text);
    if (formatted == controller.text) {
      context.showAppMessage('JSON 已是标准格式');
      return;
    }
    // 赋值会触发 _handleBodyChanged → onChanged 写回正文；随后取消输入防抖
    // 的校验定时器，用格式化后的内容立即刷新状态条。
    controller.value = TextEditingValue(
      text: formatted,
      selection: const TextSelection.collapsed(offset: 0),
    );
    state.validateTimer?.cancel();
    state.validateTimer = null;
    state.jsonError = validateDiaryJsonc(formatted);
    setState(() {});
    context.showAppMessage('JSON 已格式化');
  }

  Future<void> _deleteJsonBlock(_BlockState state) async {
    final block = state.block;
    if (block is DiaryJsonBlock && block.code.trim().isNotEmpty) {
      final confirmed = await showAppConfirm(
        context,
        title: '删除 JSON 块',
        message: '块内内容将一并删除，确定删除？',
        actionLabel: '删除',
        destructive: true,
      );
      if (!confirmed || !mounted) {
        return;
      }
    }
    if (!mounted) {
      return;
    }
    final index = _blocks.indexOf(state);
    if (index < 0) {
      return;
    }
    _blocks.removeAt(index);
    if (identical(_activeState, state)) {
      _activeState = null;
    }
    state.dispose();
    _ensureTrailingTextBlock();
    setState(() {});
    _emitChange();
  }

  /// segment 标题行：状态图标 + 标题 + 状态/进展，下方在有绑定时展示
  /// 话题与标签；整张卡片点击打开编辑弹窗。
  Widget _buildSegmentRow(_BlockState state, ColorScheme scheme) {
    final segment = state.block as DiarySegmentBlock;
    final color = switch (segment.status) {
      DiarySegmentStatus.doing => scheme.tertiary,
      DiarySegmentStatus.done => scheme.primary,
      _ => scheme.onSurfaceVariant,
    };
    final icon = switch (segment.status) {
      DiarySegmentStatus.todo => Icons.radio_button_unchecked_rounded,
      DiarySegmentStatus.doing => Icons.timelapse_rounded,
      DiarySegmentStatus.done => Icons.check_circle_rounded,
      _ => Icons.notes_rounded,
    };
    final title = segment.title.trim().isEmpty ? '未命名碎片' : segment.title;
    final meta = [
      if (segment.hasStatus) DiarySegmentStatus.label(segment.status),
    ].join(' · ');
    final hasTags = segment.tags.any((tag) => tag.trim().isNotEmpty);
    final hasTopic = segment.hasTopic;
    final hasDeltas = segment.hasDeltas;

    return Padding(
      key: ObjectKey(state),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => widget.onOpenSegment(segment),
          onSecondaryTapUp: (details) => unawaited(
            _showSegmentContextMenu(context, state, details.globalPosition),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              8,
              12,
              hasTags || hasDeltas ? 10 : 8,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, size: 16, color: color),
                    const SizedBox(width: 8),
                    if (hasTopic) ...[
                      SegmentTopicChip(
                        topic: segment.topicName.trim().isEmpty
                            ? segment.topic
                            : segment.topicName,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.style.copyWith(
                          fontWeight: FontWeight.w600,
                          fontSize:
                              (widget.style.fontSize ??
                                  AppTextSizes.bodyLarge) -
                              1,
                          color: scheme.onSurface,
                          decoration: segment.done
                              ? TextDecoration.lineThrough
                              : TextDecoration.none,
                        ),
                      ),
                    ),
                    if (meta.isNotEmpty)
                      Text(
                        meta,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                        ),
                      ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ],
                ),
                if (hasTags)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 24),
                    child: SegmentTagsChips(segment: segment),
                  ),
                if (hasDeltas)
                  Padding(
                    padding: const EdgeInsets.only(top: 6, left: 24),
                    child: SegmentDeltaChips(segment: segment),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Segment 卡片右键菜单：只放「取消 Segment」，删除仍在编辑弹窗里，
  /// 避免两个入口各写一套删除确认逻辑。
  Future<void> _showSegmentContextMenu(
    BuildContext context,
    _BlockState state,
    Offset globalPosition,
  ) async {
    final onCancelSegment = widget.onCancelSegment;
    final block = state.block;
    if (block is! DiarySegmentBlock || onCancelSegment == null) {
      return;
    }
    final overlay = Navigator.of(context).overlay?.context.findRenderObject();
    if (overlay is! RenderBox) {
      return;
    }
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem<String>(
          value: 'cancel',
          height: 36,
          child: Row(
            children: [
              Icon(Icons.undo_rounded, size: 17),
              SizedBox(width: AppSpacing.sm),
              Text('取消碎片'),
            ],
          ),
        ),
      ],
    );
    if (!mounted) {
      return;
    }
    if (selected == 'cancel') {
      onCancelSegment(block);
    }
  }

  /// JSON 块右键菜单：系统编辑项 + 「格式化 JSON」。
  Widget _buildJsonContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final state = _stateForController(editableTextState.widget.controller);
    final defaultItems = editableTextState.contextMenuButtonItems
        .map(localizedContextMenuButtonItem)
        .toList();
    final toolItems = <ContextMenuButtonItem>[
      if (state != null && state.block is DiaryJsonBlock)
        ContextMenuButtonItem(
          label: '格式化 JSON',
          onPressed: () {
            editableTextState.hideToolbar();
            _formatJsonBlock(state);
          },
        ),
    ];
    return AdaptiveTextSelectionToolbar(
      anchors: editableTextState.contextMenuAnchors,
      children: [
        ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(
          context,
          defaultItems,
        ),
        if (defaultItems.isNotEmpty && toolItems.isNotEmpty)
          const Divider(height: 1),
        ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(context, toolItems),
      ],
    );
  }

  _BlockState? _stateForController(TextEditingController controller) {
    for (final state in _blocks) {
      if (identical(state.controller, controller)) {
        return state;
      }
    }
    return null;
  }

  /// 文本块右键菜单，按"是否有选区"组装：
  ///
  /// - 有选区：系统编辑项 + 声明为 selectionOnly 的页面项（选中文字作为参数传入）；
  /// - 无选区：系统编辑项 + 「插入 JSON 块」+ 声明为 noSelectionOnly 的页面项；
  /// - always 的页面项两种场景都显示。
  ///
  /// 页面项通过 [DiaryEditorMenuEntry.visibility] 声明场景，避免出现
  /// "点了没反应"（如把空文字当路径打开）或"覆盖选区"（如插入块）的项。
  Widget _buildContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final editingController = editableTextState.widget.controller;
    final state = _stateForController(editingController);
    final selection = editingController.selection;
    final hasSelection =
        state != null &&
        state.block is DiaryTextBlock &&
        selection.isValid &&
        !selection.isCollapsed;
    final defaultItems = editableTextState.contextMenuButtonItems
        .map(localizedContextMenuButtonItem)
        .toList();

    String selectedText() {
      final text = editingController.text;
      final start = selection.start.clamp(0, text.length);
      final end = selection.end.clamp(start, text.length);
      return text.substring(start, end).trim();
    }

    bool visible(DiaryEditorMenuEntry item) => switch (item.visibility) {
      EditorContextMenuVisibility.always => true,
      EditorContextMenuVisibility.selectionOnly => hasSelection,
      EditorContextMenuVisibility.noSelectionOnly => !hasSelection,
    };

    final toolItems = <ContextMenuButtonItem>[
      if (!hasSelection)
        ContextMenuButtonItem(
          label: '插入 JSON 块',
          onPressed: () {
            editableTextState.hideToolbar();
            _activeState = state;
            insertJsonBlock();
          },
        ),
      for (final item in widget.contextMenuItems)
        if (visible(item))
          ContextMenuButtonItem(
            label: item.label,
            onPressed: () {
              editableTextState.hideToolbar();
              item.onPressed(hasSelection ? selectedText() : '');
            },
          ),
    ];

    final children = <Widget>[
      ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(context, defaultItems),
      if (defaultItems.isNotEmpty && toolItems.isNotEmpty)
        const Divider(height: 1),
      ...AdaptiveTextSelectionToolbar.getAdaptiveButtons(context, toolItems),
    ];

    return AdaptiveTextSelectionToolbar(
      anchors: editableTextState.contextMenuAnchors,
      children: children.isEmpty ? const [SizedBox.shrink()] : children,
    );
  }
}

class _BlockState {
  _BlockState({
    required this.block,
    this.controller,
    this.focusNode,
    this.placeholder = false,
  });

  DiaryBlock block;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool placeholder;

  /// 整块折叠状态。JSON 块仅编辑会话内有效。
  bool collapsed = false;
  DiaryJsoncError? jsonError;
  Timer? validateTimer;

  void dispose() {
    validateTimer?.cancel();
    controller?.dispose();
    focusNode?.dispose();
  }
}

/// 将 Flutter 默认的英文上下文菜单项标签统一为中文，与页面内其他操作保持一致。
ContextMenuButtonItem localizedContextMenuButtonItem(
  ContextMenuButtonItem item,
) {
  if (item.label != null && item.label!.trim().isNotEmpty) {
    return item;
  }
  final String? label = switch (item.type) {
    ContextMenuButtonType.cut => '剪切',
    ContextMenuButtonType.copy => '复制',
    ContextMenuButtonType.paste => '粘贴',
    ContextMenuButtonType.selectAll => '全选',
    ContextMenuButtonType.delete => '删除',
    ContextMenuButtonType.lookUp => '查询',
    ContextMenuButtonType.searchWeb => '网页搜索',
    ContextMenuButtonType.share => '分享',
    ContextMenuButtonType.liveTextInput => '扫描文本',
    ContextMenuButtonType.custom => item.label,
  };
  return ContextMenuButtonItem(
    onPressed: item.onPressed,
    type: item.type,
    label: label,
  );
}
