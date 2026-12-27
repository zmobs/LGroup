import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import 'pane_viewport.dart';

/// 副屏（右栏）固定分区页的宿主操作。
///
/// 固定分区页由页面自身页头承载，宿主通过 [PaneShellScope] 把右栏操作
/// （移到左屏 / 取消固定 / 退出双屏）注入 [PageHeader]、[PluginPageShell]
/// 与自定义页头，避免副屏再叠一层右栏标题栏造成双页头。
class PaneHostActions {
  const PaneHostActions({
    required this.unpinTooltip,
    required this.onUnpin,
    required this.onExitDual,
    this.onMoveLeft,
  });

  /// 「取消固定」（从侧栏拖入的分区）或「关闭」（默认落右屏的分区）。
  final String unpinTooltip;
  final VoidCallback onUnpin;
  final VoidCallback onExitDual;

  /// 允许在左右屏之间移动的分区才有「移到左屏」。
  final VoidCallback? onMoveLeft;
}

/// 向固定分区页下发右栏宿主操作的作用域。
class PaneShellScope extends InheritedWidget {
  const PaneShellScope({
    super.key,
    required this.actions,
    required super.child,
  });

  final PaneHostActions actions;

  static PaneHostActions? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaneShellScope>()?.actions;

  @override
  bool updateShouldNotify(PaneShellScope oldWidget) =>
      oldWidget.actions != actions;
}

/// 页头里的右栏操作入口：只占一个紧凑菜单按钮，不在窄栏挤占页头。
///
/// 不在 [PaneShellScope] 下（主屏 / 单屏 / 独立入口）时不渲染任何内容。
class PaneHostActionButtons extends StatelessWidget {
  const PaneHostActionButtons({super.key});

  @override
  Widget build(BuildContext context) {
    final actions = PaneShellScope.maybeOf(context);
    if (actions == null) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<_PaneHostAction>(
      key: const ValueKey('pane-host-actions'),
      tooltip: '右栏操作',
      padding: EdgeInsets.zero,
      iconSize: 18,
      icon: Icon(Icons.vertical_split_rounded, color: scheme.onSurfaceVariant),
      constraints: const BoxConstraints(minWidth: 180),
      onSelected: (_PaneHostAction action) {
        switch (action) {
          case _PaneHostAction.moveLeft:
            actions.onMoveLeft?.call();
            break;
          case _PaneHostAction.unpin:
            actions.onUnpin();
            break;
          case _PaneHostAction.exitDual:
            actions.onExitDual();
            break;
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<_PaneHostAction>>[
        if (actions.onMoveLeft != null)
          PopupMenuItem(
            key: const ValueKey('dual-pane-move-left'),
            value: _PaneHostAction.moveLeft,
            child: _PaneMenuItem(
              icon: Icons.keyboard_tab_rounded,
              label: '移到左屏',
            ),
          ),
        PopupMenuItem(
          value: _PaneHostAction.unpin,
          child: _PaneMenuItem(
            icon: Icons.close_rounded,
            label: actions.unpinTooltip,
          ),
        ),
        PopupMenuItem(
          value: _PaneHostAction.exitDual,
          child: _PaneMenuItem(
            icon: Icons.close_fullscreen_rounded,
            label: '退出双屏',
          ),
        ),
      ],
    );
  }
}

enum _PaneHostAction { moveLeft, unpin, exitDual }

class _PaneMenuItem extends StatelessWidget {
  const _PaneMenuItem({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: AppSpacing.sm),
        Text(label),
      ],
    );
  }
}

/// 生产环境用作插件 `env.pane` 的兜底，避免调用方各自硬编码字符串。
String paneRoleWireOf(BuildContext context) =>
    (PaneViewport.maybeOf(context)?.paneRole ?? PaneRole.single).wire;
