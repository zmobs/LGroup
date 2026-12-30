import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/design_tokens.dart';
import '../../../../widgets/app_loading.dart';
import '../application/dashboard_service.dart';
import '../domain/dashboard_panel.dart';
import 'dashboard_card_registry.dart';
import 'dashboard_card_ui.dart';

Future<void> showDashboardManagerDialog(
  BuildContext context,
  DashboardService service,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => DashboardManagerDialog(service: service),
  );
}

/// 选择顶部实时面板：从全部可用面板里独立挑最多 4 个。
///
/// 页面本身固定展示全部面板，不在这里做页面级勾选；这里只调整顶部曝光位
/// 与自动刷新设置。
class DashboardManagerDialog extends StatefulWidget {
  const DashboardManagerDialog({super.key, required this.service});

  final DashboardService service;

  @override
  State<DashboardManagerDialog> createState() => _DashboardManagerDialogState();
}

class _DashboardManagerDialogState extends State<DashboardManagerDialog> {
  late final List<DashboardPanel> _panels = widget.service.availablePanels;
  final List<String> _selected = [];
  final Map<String, bool> _ready = {};

  bool _autoRefresh = true;
  int _refreshMinutes = DashboardService.defaultRefreshMinutes;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSelection());
  }

  Future<void> _loadSelection() async {
    await widget.service.load();
    if (!mounted) {
      return;
    }
    setState(() {
      _selected
        ..clear()
        ..addAll(widget.service.homePanelIds);
      _autoRefresh = widget.service.autoRefresh;
      _refreshMinutes = widget.service.refreshMinutes;
    });
    for (final panel in _panels) {
      unawaited(_checkReady(panel));
    }
  }

  Future<void> _checkReady(DashboardPanel panel) async {
    final ready = await panel.isReady?.call() ?? true;
    if (!mounted) {
      return;
    }
    setState(() {
      _ready[panel.id] = ready;
      if (!ready) {
        _selected.remove(panel.id);
      }
    });
  }

  /// 打开插件的配置界面（DSL settings ui.json）；保存后重新判定可用性。
  Future<void> _openSettings(DashboardPanel panel) async {
    final binding = DashboardCardRegistry.dslFor(panel.id);
    if (binding?.settings == null) {
      return;
    }
    await showDashboardCardSettingsDialog(
      context,
      binding: binding!,
      service: widget.service,
      panel: panel,
    );
    // 设置页保存后立即让卡片重新取状态，并刷新该面板数据源，不用等下一个周期。
    widget.service.notifyUiChanged();
    final sourceId = panel.dataSourceId;
    if (sourceId != null) {
      unawaited(widget.service.refreshDataSource(sourceId));
    }
    if (mounted) {
      await _checkReady(panel);
    }
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    await widget.service.setAutoRefresh(_autoRefresh);
    await widget.service.setRefreshMinutes(_refreshMinutes);
    await widget.service.setHomePanelIds(_selected);
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  void _toggle(DashboardPanel panel, bool? selected) {
    if (selected == null) {
      return;
    }
    setState(() {
      if (selected) {
        if (_selected.length >= DashboardService.maxWidgets) {
          return;
        }
        _selected.add(panel.id);
      } else {
        _selected.remove(panel.id);
      }
    });
  }

  void _move(int index, int offset) {
    final target = index + offset;
    if (target < 0 || target >= _selected.length) {
      return;
    }
    setState(() {
      final id = _selected.removeAt(index);
      _selected.insert(target, id);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final full = _selected.length >= DashboardService.maxWidgets;

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.pin_outlined, size: 22),
          SizedBox(width: 8),
          Text('选择顶部实时面板'),
        ],
      ),
      content: SizedBox(
        width: 600,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '从全部千里眼面板中选择最多 '
              '${DashboardService.maxWidgets} 个放到主界面顶部；'
              '页面本身固定展示全部面板，不受这里影响。',
              style: TextStyle(
                fontSize: AppTextSizes.body,
                height: 1.6,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _buildRefreshSettings(scheme),
            const SizedBox(height: 12),
            Text(
              '已置顶 ${_selected.length}/${DashboardService.maxWidgets}',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final group in _groupedPanels())
                      _buildGroup(group, full: full, scheme: scheme),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving ? null : () => unawaited(_save()),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: AppLoadingIndicator(strokeWidth: 2),
                )
              : const Text('保存'),
        ),
      ],
    );
  }

  List<MapEntry<String, List<DashboardPanel>>> _groupedPanels() {
    final groups = <String, List<DashboardPanel>>{};
    for (final panel in _panels) {
      (groups[panel.group] ??= <DashboardPanel>[]).add(panel);
    }
    return groups.entries.toList();
  }

  Widget _buildRefreshSettings(ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(Icons.autorenew_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自动刷新',
                      style: TextStyle(
                        fontSize: AppTextSizes.body,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      '按设定频率刷新所有拉取型面板',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _autoRefresh,
                onChanged: (value) => setState(() => _autoRefresh = value),
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(width: 26),
              Text(
                '刷新频率',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              DropdownButton<int>(
                value: _refreshMinutes,
                isDense: true,
                underline: const SizedBox.shrink(),
                onChanged: _autoRefresh
                    ? (value) {
                        if (value != null) {
                          setState(() => _refreshMinutes = value);
                        }
                      }
                    : null,
                items: [
                  for (final minutes in DashboardService.refreshMinuteOptions)
                    DropdownMenuItem(
                      value: minutes,
                      child: Text(
                        '每 $minutes 分钟',
                        style: const TextStyle(fontSize: AppTextSizes.small),
                      ),
                    ),
                ],
              ),
            ],
          ),
          Row(
            children: [
              const SizedBox(width: 26),
              Text(
                '手动刷新',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              ListenableBuilder(
                listenable: widget.service,
                builder: (context, _) {
                  final refreshing = widget.service.refreshing;
                  return TextButton.icon(
                    onPressed: refreshing
                        ? null
                        : () => unawaited(widget.service.refreshNow()),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    icon: refreshing
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: AppLoadingIndicator(strokeWidth: 1.8),
                          )
                        : const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(
                      refreshing ? '刷新中…' : '立即刷新',
                      style: const TextStyle(fontSize: AppTextSizes.small),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGroup(
    MapEntry<String, List<DashboardPanel>> group, {
    required bool full,
    required ColorScheme scheme,
  }) {
    final grouped = group.key.isNotEmpty && group.value.length > 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (grouped)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 2),
            child: Row(
              children: [
                Icon(
                  group.value.first.icon,
                  size: 15,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  group.key,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w700,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        for (final panel in group.value)
          _itemTile(panel, full: full, scheme: scheme, indented: grouped),
      ],
    );
  }

  Widget _itemTile(
    DashboardPanel panel, {
    required bool full,
    required ColorScheme scheme,
    required bool indented,
  }) {
    final ready = _ready[panel.id];
    final checked = _selected.contains(panel.id);
    final checking = ready == null;
    final index = _selected.indexOf(panel.id);
    final detail = checked
        ? (index == 0 ? '顶部第 1 个' : '顶部第 ${index + 1} 个')
        : (ready == false ? '需先在插件页完成配置' : panel.description);

    return CheckboxListTile(
      value: checked,
      onChanged: checking || ready == false || (full && !checked)
          ? null
          : (value) => _toggle(panel, value),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.only(left: indented ? 18 : 0),
      dense: true,
      secondary: checking
          ? const SizedBox(
              width: 16,
              height: 16,
              child: AppLoadingIndicator(strokeWidth: 1.8),
            )
          : Icon(
              panel.icon,
              size: 20,
              color: ready == false
                  ? scheme.onSurfaceVariant.withValues(alpha: 0.45)
                  : scheme.primary,
            ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              panel.title,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.bodyLarge,
                fontWeight: FontWeight.w600,
                color: ready == false
                    ? scheme.onSurface.withValues(alpha: 0.6)
                    : scheme.onSurface,
              ),
            ),
          ),
          if (checked) ...[
            const SizedBox(width: AppSpacing.xs),
            SizedBox(
              width: 52,
              height: 28,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    onPressed: index > 0 ? () => _move(index, -1) : null,
                    tooltip: '上移',
                    icon: const Icon(Icons.arrow_upward_rounded, size: 15),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 26,
                      height: 26,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  IconButton(
                    onPressed: index < _selected.length - 1
                        ? () => _move(index, 1)
                        : null,
                    tooltip: '下移',
                    icon: const Icon(Icons.arrow_downward_rounded, size: 15),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 26,
                      height: 26,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ],
              ),
            ),
          ],
          if (DashboardCardRegistry.hasSettings(panel.id))
            IconButton(
              onPressed: () => unawaited(_openSettings(panel)),
              tooltip: '配置面板',
              icon: const Icon(Icons.settings_outlined, size: 16),
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints.tightFor(width: 26, height: 26),
              padding: EdgeInsets.zero,
            ),
        ],
      ),
      subtitle: Text(
        detail,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: AppTextSizes.small,
          height: 1.4,
          color: ready == false
              ? scheme.onSurfaceVariant.withValues(alpha: 0.6)
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
