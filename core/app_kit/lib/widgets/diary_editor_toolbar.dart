import 'package:flutter/material.dart';

import '../core/design_tokens.dart';

/// 日记保存状态。
enum DiarySaveState { idle, saving, saved }

/// 日记编辑器的视图模式。
enum DiaryEditorMode { edit, split, preview }

/// 编辑器顶栏工具条：独立的卡片，单排展示视图模式、字号、插入 JSON、字数/保存状态与侧栏显隐。
/// 原先这些控件竖排在右侧「功能面板」里，占用大量高度。
class DiaryEditorToolbar extends StatelessWidget {
  const DiaryEditorToolbar({
    super.key,
    required this.wordCount,
    required this.saveState,
    required this.mode,
    required this.onModeChanged,
    required this.fontSize,
    required this.minFontSize,
    required this.maxFontSize,
    required this.defaultFontSize,
    required this.onFontSizeChanged,
    required this.onResetFontSize,
    this.sidePanelVisible = true,
    this.onToggleSidePanel,
    this.onInsertJson,
    this.sectionHeader,
  });

  final int wordCount;
  final DiarySaveState saveState;
  final DiaryEditorMode mode;
  final ValueChanged<DiaryEditorMode> onModeChanged;
  final double fontSize;
  final double minFontSize;
  final double maxFontSize;
  final double defaultFontSize;
  final ValueChanged<int> onFontSizeChanged;
  final VoidCallback onResetFontSize;
  final bool sidePanelVisible;

  /// 为 null 时不显示侧栏显隐按钮（例如日历已托管到双屏右栏）。
  final VoidCallback? onToggleSidePanel;
  final VoidCallback? onInsertJson;

  /// 排在工具栏最左侧的分区标题，由日记页注入「碎片」按钮；为 null 时不显示。
  final Widget? sectionHeader;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final modeIcon = switch (mode) {
      DiaryEditorMode.edit => Icons.edit_outlined,
      DiaryEditorMode.split => Icons.vertical_split_outlined,
      DiaryEditorMode.preview => Icons.visibility_outlined,
    };
    final modeLabel = switch (mode) {
      DiaryEditorMode.edit => '编辑',
      DiaryEditorMode.split => '分屏预览',
      DiaryEditorMode.preview => '预览',
    };

    return SizedBox(
      width: double.infinity,
      height: 56,
      child: Card(
        margin: EdgeInsets.zero,
        color: scheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        elevation: 1,
        shadowColor: scheme.shadow.withValues(alpha: 0.12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.lg),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Row(
            children: [
              if (sectionHeader != null) ...[
                // 分区按钮再多也不允许把工具栏撑破：双屏/窄窗口下按比例收缩，
                // 超宽时在自身区域内横滚。
                Flexible(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: sectionHeader!,
                    ),
                  ),
                ),
                _divider(scheme),
              ],
              // 工具栏在双屏/窄窗口下会被压到半宽：右侧控件改为横向可滚动，
              // 内容不足时仍贴右显示，避免 RenderFlex 溢出。
              Expanded(
                flex: 5,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                        ),
                        child: Text(
                          '$wordCount 字',
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurfaceVariant.withValues(
                              alpha: 0.75,
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: AppSpacing.sm),
                        child: DiarySaveIndicator(state: saveState),
                      ),
                      _divider(scheme),
                      if (onInsertJson != null) ...[
                        _toolIconButton(
                          onPressed: onInsertJson,
                          tooltip: '插入 JSON 块',
                          icon: Icons.data_object_rounded,
                          scheme: scheme,
                        ),
                        _divider(scheme),
                      ],
                      _toolIconButton(
                        onPressed: fontSize > minFontSize
                            ? () => onFontSizeChanged(-1)
                            : null,
                        tooltip: '减小字号',
                        icon: Icons.remove_rounded,
                        scheme: scheme,
                      ),
                      SizedBox(
                        width: 26,
                        child: Text(
                          '${fontSize.round()}',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      _toolIconButton(
                        onPressed: fontSize < maxFontSize
                            ? () => onFontSizeChanged(1)
                            : null,
                        tooltip: '增大字号',
                        icon: Icons.add_rounded,
                        scheme: scheme,
                      ),
                      if (fontSize != defaultFontSize)
                        _toolIconButton(
                          onPressed: onResetFontSize,
                          tooltip: '重置字号',
                          icon: Icons.restart_alt_rounded,
                          scheme: scheme,
                        ),
                      _divider(scheme),
                      PopupMenuButton<DiaryEditorMode>(
                        tooltip: '视图模式：$modeLabel',
                        onSelected: onModeChanged,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        itemBuilder: (context) => const [
                          PopupMenuItem(
                            value: DiaryEditorMode.edit,
                            child: Text('编辑'),
                          ),
                          PopupMenuItem(
                            value: DiaryEditorMode.split,
                            child: Text('分屏预览'),
                          ),
                          PopupMenuItem(
                            value: DiaryEditorMode.preview,
                            child: Text('预览'),
                          ),
                        ],
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                modeIcon,
                                size: 17,
                                color: scheme.onSurfaceVariant,
                              ),
                              const AppGap.xs(),
                              Text(
                                modeLabel,
                                style: TextStyle(
                                  fontSize: AppTextSizes.small,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.arrow_drop_down_rounded,
                                size: 18,
                                color: scheme.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (onToggleSidePanel != null) ...[
                        _divider(scheme),
                        IconButton(
                          onPressed: onToggleSidePanel,
                          tooltip: sidePanelVisible ? '隐藏功能面板' : '展开功能面板',
                          icon: Icon(
                            sidePanelVisible
                                ? Icons.view_sidebar_rounded
                                : Icons.view_sidebar_outlined,
                            size: 18,
                          ),
                          color: scheme.onSurfaceVariant,
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _divider(ColorScheme scheme) => SizedBox(
    width: 1,
    height: 18,
    child: ColoredBox(color: scheme.outlineVariant.withValues(alpha: 0.5)),
  );

  Widget _toolIconButton({
    required VoidCallback? onPressed,
    required String tooltip,
    required IconData icon,
    required ColorScheme scheme,
  }) {
    return IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon, size: 17),
      color: scheme.onSurfaceVariant,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
    );
  }
}

/// 字数右侧的保存状态指示器。
class DiarySaveIndicator extends StatelessWidget {
  const DiarySaveIndicator({super.key, required this.state});

  final DiarySaveState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final IconData icon;
    final String label;
    final Color color;

    switch (state) {
      case DiarySaveState.saving:
        icon = Icons.cloud_upload_outlined;
        label = '保存中…';
        color = scheme.onSurfaceVariant;
      case DiarySaveState.saved:
        icon = Icons.cloud_done_outlined;
        label = '已保存';
        color = scheme.primary;
      case DiarySaveState.idle:
        icon = Icons.cloud_outlined;
        label = '未保存';
        color = scheme.onSurfaceVariant.withValues(alpha: 0.7);
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Text(
          label,
          style: TextStyle(
            fontSize: AppTextSizes.small,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ],
    );
  }
}
