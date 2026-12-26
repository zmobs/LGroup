import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/js_console/js_console_service.dart';
import '../core/design_tokens.dart';

/// JS 命令行面板（双屏右栏内置小工具）。
///
/// 交互按 Node REPL 的习惯来：Enter 执行，括号/引号没闭合时自动续行，
/// ↑/↓ 翻历史，Ctrl+L 清屏。
class JsConsolePanel extends StatefulWidget {
  const JsConsolePanel({
    super.key,
    required this.service,
    required this.onClose,
    this.onResize,
    this.showHeader = true,
  });

  final JsConsoleService service;
  final VoidCallback onClose;

  /// 拖动标题栏上沿调整高度，参数是本次拖动的纵向增量。
  final ValueChanged<double>? onResize;

  /// 是否显示面板自带标题栏；嵌入右栏时由右栏外壳提供标题与关闭按钮。
  final bool showHeader;

  @override
  State<JsConsolePanel> createState() => _JsConsolePanelState();
}

class _JsConsolePanelState extends State<JsConsolePanel> {
  static const TextStyle _monoStyle = TextStyle(
    fontFamily: 'Consolas',
    fontFamilyFallback: ['Cascadia Mono', 'Courier New'],
    fontSize: AppTextSizes.bodyLarge,
    height: 1.45,
  );

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _focusNode = FocusNode(onKeyEvent: _handleKey);

  int? _historyIndex;
  String _draft = '';

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_handleServiceChanged);
    unawaited(widget.service.loadHistory());
  }

  @override
  void didUpdateWidget(covariant JsConsolePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      oldWidget.service.removeListener(_handleServiceChanged);
      widget.service.addListener(_handleServiceChanged);
    }
  }

  @override
  void dispose() {
    widget.service.removeListener(_handleServiceChanged);
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleServiceChanged() {
    if (!mounted) {
      return;
    }
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd());
  }

  void _scrollToEnd() {
    if (!_scrollController.hasClients) {
      return;
    }
    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (event.logicalKey == LogicalKeyboardKey.keyL &&
        keyboard.isControlPressed) {
      widget.service.clear();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed || keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      return _browseHistory(older: true);
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      return _browseHistory(older: false);
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _browseHistory({required bool older}) {
    final history = widget.service.history;
    if (history.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (older) {
      if (_historyIndex == null) {
        final text = _controller.text;
        if (text.isNotEmpty) {
          _draft = text;
        }
        _historyIndex = history.length - 1;
      } else if (_historyIndex! > 0) {
        _historyIndex = _historyIndex! - 1;
      } else {
        return KeyEventResult.handled;
      }
      _setInput(history[_historyIndex!]);
      return KeyEventResult.handled;
    }

    if (_historyIndex == null) {
      return KeyEventResult.ignored;
    }
    if (_historyIndex! < history.length - 1) {
      _historyIndex = _historyIndex! + 1;
      _setInput(history[_historyIndex!]);
    } else {
      _historyIndex = null;
      _setInput(_draft);
      _draft = '';
    }
    return KeyEventResult.handled;
  }

  void _setInput(String text) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _submit() {
    final text = _controller.text;
    if (text.trim().isEmpty && !widget.service.isContinuation) {
      return;
    }
    widget.service.submit(text);
    _controller.clear();
    _historyIndex = null;
    _draft = '';
    _focusNode.requestFocus();
  }

  Widget _buildLine(BuildContext context, JsConsoleLine line) {
    final scheme = Theme.of(context).colorScheme;
    final text = _monoStyle.copyWith(
      color: switch (line.kind) {
        JsConsoleLineKind.input => scheme.onSurface,
        JsConsoleLineKind.output => scheme.onSurfaceVariant,
        JsConsoleLineKind.error => scheme.error,
        JsConsoleLineKind.notice => scheme.onSurfaceVariant.withValues(
          alpha: 0.7,
        ),
      },
      fontStyle: line.kind == JsConsoleLineKind.notice
          ? FontStyle.italic
          : FontStyle.normal,
    );

    if (line.kind == JsConsoleLineKind.input) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 1),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('> ', style: text.copyWith(color: scheme.primary)),
            Expanded(child: SelectableText(line.text, style: text)),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(left: 14, bottom: 1),
      child: SelectableText(line.text, style: text),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final service = widget.service;

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      child: Column(
        children: [
          if (widget.showHeader) _buildHeader(context),
          Expanded(
            child: service.lines.isEmpty
                ? _buildInputHint(context)
                : Scrollbar(
                    controller: _scrollController,
                    child: SelectionArea(
                      child: ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                        itemCount: service.lines.length,
                        itemBuilder: (context, index) =>
                            _buildLine(context, service.lines[index]),
                      ),
                    ),
                  ),
          ),
          Divider(
            height: 1,
            color: scheme.outlineVariant.withValues(alpha: 0.4),
          ),
          _buildInputRow(context),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: widget.onResize == null
          ? MouseCursor.defer
          : SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: widget.onResize == null
            ? null
            : (details) => widget.onResize!(-details.delta.dy),
        child: SizedBox(
          height: 38,
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(Icons.terminal_rounded, size: 16, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                'JS 控制台',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'QuickJS · Enter 执行',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const Spacer(),
              _HeaderAction(
                icon: Icons.cleaning_services_outlined,
                label: '清空',
                onTap: widget.service.clear,
              ),
              _HeaderAction(
                icon: Icons.restart_alt_rounded,
                label: '重置会话',
                onTap: widget.service.resetSession,
              ),
              const SizedBox(width: 4),
              IconButton(
                onPressed: widget.onClose,
                tooltip: '收起控制台',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.keyboard_arrow_down_rounded),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  /// 不是空态：输入框上方的用法示例提示。
  Widget _buildInputHint(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hint = _monoStyle.copyWith(
      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Align(
        alignment: Alignment.topLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('输入 JS 表达式，Enter 得到结果：', style: hint),
            const SizedBox(height: 4),
            SelectableText(
              '123 + 456\nMath.sqrt(123)\n[1, 2, 3].map((x) => x * 2)\nconst rate = 0.06; 1000 * (1 + rate) ** 12',
              style: hint,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputRow(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
      alignment: Alignment.centerLeft,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            '${widget.service.prompt} ',
            style: _monoStyle.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          Expanded(
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              autofocus: true,
              maxLines: 1,
              style: _monoStyle.copyWith(color: scheme.onSurface),
              cursorColor: scheme.primary,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: widget.service.isContinuation
                    ? '继续输入，空行结束'
                    : '输入 JS，Enter 执行；↑↓ 历史',
                hintStyle: _monoStyle.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
          IconButton(
            onPressed: _submit,
            tooltip: '执行（Enter）',
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.keyboard_return_rounded),
          ),
        ],
      ),
    );
  }
}

class _HeaderAction extends StatelessWidget {
  const _HeaderAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
