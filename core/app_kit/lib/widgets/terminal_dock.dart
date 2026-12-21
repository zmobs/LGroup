import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../services/js_console/js_console_service.dart';
import 'js_console_panel.dart';

/// 底部控制台展示区：承载 JS 控制台。
class TerminalDock extends StatelessWidget {
  const TerminalDock({
    super.key,
    required this.consoleOpen,
    required this.consoleService,
    required this.onCloseConsole,
    this.onResize,
  });

  final bool consoleOpen;
  final JsConsoleService consoleService;
  final VoidCallback onCloseConsole;
  final ValueChanged<double>? onResize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      child: Column(
        children: [
          _DockHeader(onResize: onResize),
          Expanded(
            child: JsConsolePanel(
              service: consoleService,
              onClose: onCloseConsole,
              onResize: onResize,
            ),
          ),
        ],
      ),
    );
  }
}

class _DockHeader extends StatelessWidget {
  const _DockHeader({this.onResize});

  final ValueChanged<double>? onResize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: onResize == null
          ? MouseCursor.defer
          : SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: onResize == null
            ? null
            : (details) => onResize!(-details.delta.dy),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          alignment: Alignment.centerLeft,
          child: Row(
            children: [
              Icon(Icons.terminal_rounded, size: 15, color: scheme.primary),
              const SizedBox(width: AppSpacing.sm),
              Text(
                '控制台',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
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
