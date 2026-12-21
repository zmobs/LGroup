import 'dart:async';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart'
    show RunOn;
import 'package:flutter/material.dart';

import '../../../../core/app_confirm.dart';
import '../../../../core/design_tokens.dart';
import '../../application/attention_rule_service.dart';
import '../../application/dashboard_service.dart';
import '../../domain/attention_rule.dart';
import '../../domain/dashboard_panel.dart';

/// 新建 / 编辑一条条件提醒规则。
///
/// 指标列表只列当前已有数值的指标：v1 不支持状态与文本指标，避免用户配出
/// 永远不会触发的规则。没有指标时给出明确空态，提示先刷新面板。
Future<void> showAttentionRuleEditor(
  BuildContext context, {
  required DashboardService dashboard,
  required AttentionRuleService rules,
  AttentionRule? initial,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => AttentionRuleEditorDialog(
      dashboard: dashboard,
      rules: rules,
      initial: initial,
    ),
  );
}

class AttentionRuleEditorDialog extends StatefulWidget {
  const AttentionRuleEditorDialog({
    super.key,
    required this.dashboard,
    required this.rules,
    this.initial,
  });

  final DashboardService dashboard;
  final AttentionRuleService rules;
  final AttentionRule? initial;

  @override
  State<AttentionRuleEditorDialog> createState() =>
      _AttentionRuleEditorDialogState();
}

class _AttentionRuleEditorDialogState extends State<AttentionRuleEditorDialog> {
  final _formKey = GlobalKey<FormState>();
  late final List<DashboardPanel> _panels;
  late String _panelId;
  String? _metricId;
  late AttentionComparator _comparator;
  AttentionDeliveryKind? _delivery;
  late bool _enabled;

  /// 触发范围：false = 只在本机评估（默认），true = 账号下所有在线设备都评估。
  bool _runOnAll = false;
  late final TextEditingController _threshold;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _panels = widget.dashboard.availablePanels;
    final initial = widget.initial;
    _panelId = initial?.panelId ?? (_panels.isEmpty ? '' : _panels.first.id);
    _metricId = initial?.metricId;
    _comparator = initial?.comparator ?? AttentionComparator.gte;
    _delivery = initial?.delivery;
    _enabled = initial?.enabled ?? true;
    _runOnAll = initial?.runOn?.isAll ?? false;
    _threshold = TextEditingController(
      text: initial == null ? '' : _formatThreshold(initial.threshold),
    );
  }

  @override
  void dispose() {
    _threshold.dispose();
    super.dispose();
  }

  String get _localDeviceId => widget.rules.deviceId?.trim() ?? '';

  /// 正在编辑的规则是否绑定在另一台设备（本机不会评估）。
  bool get _runOnBoundElsewhere {
    final scope = widget.initial?.runOn;
    if (scope == null || scope.isAll) {
      return false;
    }
    if (_localDeviceId.isEmpty) {
      return true;
    }
    return !scope.matches(_localDeviceId);
  }

  List<DashboardMetricOption> get _numericMetrics {
    final panel = _panel;
    if (panel == null) {
      return const [];
    }
    return [
      for (final entry in widget.dashboard.metricsForPanel(panel).entries)
        if (entry.value.value != null)
          DashboardMetricOption(entry.key, entry.value.label),
    ];
  }

  DashboardPanel? get _panel {
    for (final panel in _panels) {
      if (panel.id == _panelId) {
        return panel;
      }
    }
    return null;
  }

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) {
      return;
    }
    final metricId = _metricId;
    if (metricId == null) {
      return;
    }
    setState(() => _saving = true);
    final initial = widget.initial;
    final rule = AttentionRule(
      id:
          initial?.id ??
          'rule_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
      panelId: _panelId,
      metricId: metricId,
      comparator: _comparator,
      threshold: num.parse(_threshold.text.trim()),
      delivery: _delivery,
      enabled: _enabled,
      // 打开开关就是全部设备；关掉时：原来是全部就切回本机，否则保持原绑定
      // （新建传 null，由服务按本机设备标识归一成「仅本机」）。
      runOn: _runOnAll
          ? const RunOn.all()
          : (initial?.runOn?.isAll ?? false)
          ? (_localDeviceId.isEmpty ? null : RunOn.one(_localDeviceId))
          : initial?.runOn,
    );
    await widget.rules.upsertRule(rule);
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final initial = widget.initial;
    if (initial == null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条条件提醒？',
      message: '删除后不再评估「${initial.metricId}」这条规则，运行状态一并清除。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await widget.rules.removeRule(initial.id);
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = _numericMetrics;
    final metricId =
        _metricId != null && metrics.any((option) => option.id == _metricId)
        ? _metricId
        : (metrics.isEmpty ? null : metrics.first.id);
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.rule_outlined, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Text(widget.initial == null ? '新建条件提醒' : '编辑条件提醒'),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _panelId.isEmpty ? null : _panelId,
                decoration: const InputDecoration(labelText: '面板'),
                items: [
                  for (final panel in _panels)
                    DropdownMenuItem(value: panel.id, child: Text(panel.title)),
                ],
                onChanged: (value) => setState(() {
                  _panelId = value ?? '';
                  _metricId = null;
                }),
              ),
              const SizedBox(height: AppSpacing.md),
              if (metrics.isEmpty)
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(AppRadii.md),
                  ),
                  child: Text(
                    '这个面板还没有数值指标。先刷新一次大盘，再来配置条件提醒。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              else ...[
                DropdownButtonFormField<String>(
                  initialValue: metricId,
                  decoration: const InputDecoration(labelText: '指标'),
                  hint: const Text('选择数值指标'),
                  validator: (value) => value == null ? '请选择数值指标' : null,
                  items: [
                    for (final option in metrics)
                      DropdownMenuItem(
                        value: option.id,
                        child: Text(option.label),
                      ),
                  ],
                  onChanged: (value) => setState(() => _metricId = value),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<AttentionComparator>(
                        initialValue: _comparator,
                        decoration: const InputDecoration(labelText: '比较方式'),
                        items: [
                          for (final comparator in AttentionComparator.values)
                            DropdownMenuItem(
                              value: comparator,
                              child: Text(_comparatorText(comparator)),
                            ),
                        ],
                        onChanged: (value) => setState(
                          () => _comparator = value ?? AttentionComparator.gte,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: TextFormField(
                        controller: _threshold,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(labelText: '阈值'),
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return '请输入阈值';
                          }
                          return num.tryParse(value.trim()) == null
                              ? '请输入数字'
                              : null;
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                DropdownButtonFormField<AttentionDeliveryKind?>(
                  initialValue: _delivery,
                  decoration: const InputDecoration(labelText: '提醒方式'),
                  items: [
                    const DropdownMenuItem<AttentionDeliveryKind?>(
                      value: null,
                      child: Text('跟随全局设置'),
                    ),
                    for (final kind in AttentionDeliveryKind.values)
                      DropdownMenuItem<AttentionDeliveryKind?>(
                        value: kind,
                        child: Text(kind.label),
                      ),
                  ],
                  onChanged: (value) => setState(() => _delivery = value),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (_runOnBoundElsewhere)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                    child: Text(
                      '这条规则绑定在另一台设备，本机不会评估；打开下方开关可让所有设备都触发。',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('所有设备都触发'),
                  subtitle: _runOnAll
                      ? Text(
                          '账号下每台在线设备都会评估这条规则；靠状态同步去重，仍可能重复弹一次。',
                          style: TextStyle(
                            fontSize: AppTextSizes.caption,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : null,
                  value: _runOnAll,
                  onChanged: (value) => setState(() => _runOnAll = value),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用这条规则'),
                  value: _enabled,
                  onChanged: (value) => setState(() => _enabled = value),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (widget.initial != null)
          TextButton(
            onPressed: _saving ? null : () => unawaited(_delete()),
            child: const Text('删除'),
          ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _saving || metrics.isEmpty
              ? null
              : () => unawaited(_save()),
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('保存'),
        ),
      ],
    );
  }

  static String _comparatorText(AttentionComparator comparator) {
    return switch (comparator) {
      AttentionComparator.gte => '大于等于 ≥',
      AttentionComparator.gt => '大于 >',
      AttentionComparator.lte => '小于等于 ≤',
      AttentionComparator.lt => '小于 <',
    };
  }

  static String _formatThreshold(num value) {
    return value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toString();
  }
}

class DashboardMetricOption {
  const DashboardMetricOption(this.id, this.label);

  final String id;
  final String label;
}
