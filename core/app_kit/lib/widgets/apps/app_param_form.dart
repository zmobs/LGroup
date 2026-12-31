import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:lgroup_app_core/app_core.dart';

import '../../core/app_confirm.dart';
import '../../core/design_tokens.dart';

/// Schema 驱动的应用运行参数表单。
///
/// 参数列表与控件完全由 [AppParamSchema]（即执行端上报的 JSON Schema +
/// `x-lgroup` 元数据）决定，不写死任何应用字段；[value] 与 [onChanged] 都使用
/// 「与默认值的差异」形状（即 `topic.invokeArgs` 的落库形状）。
class AppParamForm extends StatefulWidget {
  const AppParamForm({
    super.key,
    required this.schema,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final AppParamSchema schema;
  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool enabled;

  @override
  State<AppParamForm> createState() => _AppParamFormState();
}

class _AppParamFormState extends State<AppParamForm> {
  bool _advancedExpanded = false;

  @override
  void initState() {
    super.initState();
    _advancedExpanded = _hasNonDefaultAdvanced(widget.value);
  }

  @override
  void didUpdateWidget(covariant AppParamForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.schema.parameters != widget.schema.parameters) {
      _advancedExpanded = _hasNonDefaultAdvanced(widget.value);
    }
  }

  bool _hasNonDefaultAdvanced(Map<String, dynamic> stored) {
    for (final field in widget.schema.advancedFields) {
      if (stored.containsKey(field.name)) {
        return true;
      }
    }
    return false;
  }

  void _emit(Map<String, dynamic> effective) {
    widget.onChanged(widget.schema.diffFromDefaults(effective));
  }

  @override
  Widget build(BuildContext context) {
    final schema = widget.schema;
    if (schema.isEmpty) {
      return const SizedBox.shrink();
    }
    final effective = schema.withDefaults(widget.value);
    final basic = schema.fields
        .where((field) => !field.meta.advanced)
        .toList(growable: false);
    final advanced = schema.advancedFields;
    final children = <Widget>[];
    for (final group in schema.groups) {
      final groupBasic = group.fields
          .where((field) => !field.meta.advanced)
          .toList(growable: false);
      if (groupBasic.isEmpty) {
        continue;
      }
      if (schema.groups.length > 1 || group.name != '参数') {
        children.add(_GroupLabel(name: group.name));
      }
      for (final field in groupBasic) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: _buildField(context, field, effective),
          ),
        );
      }
    }
    if (advanced.isNotEmpty) {
      children.add(
        Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const ValueKey<String>('app-param-advanced'),
            initiallyExpanded: _advancedExpanded,
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            onExpansionChanged: (expanded) {
              _advancedExpanded = expanded;
            },
            title: Row(
              children: <Widget>[
                const Icon(Icons.tune_rounded, size: 16),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '高级选项',
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                if (_hasNonDefaultAdvanced(widget.value)) ...<Widget>[
                  const SizedBox(width: AppSpacing.xs),
                  _Badge(
                    label:
                        '${advanced.where((f) => widget.value.containsKey(f.name)).length} 项已改',
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ],
              ],
            ),
            children: <Widget>[
              for (final field in advanced)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: _buildField(context, field, effective),
                ),
            ],
          ),
        ),
      );
    }
    if (basic.isEmpty && advanced.isEmpty) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  Widget _buildField(
    BuildContext context,
    AppParamField field,
    Map<String, dynamic> effective,
  ) {
    final value = effective[field.name];
    final riskySelected = field.meta.riskyValues.contains(
      value is String ? value : '',
    );
    final fieldKey = ValueKey<String>('app-param-${field.name}');
    final scheme = Theme.of(context).colorScheme;
    Widget control;
    switch (field.widget) {
      case 'switch':
        control = _buildSwitch(field, value == true);
      case 'select':
        control = _buildSelect(field, value is String ? value : '');
      case 'multiSelect':
        control = _buildMultiSelect(field, value is List ? value : const []);
      case 'number':
        control = _buildTextInput(
          context,
          field,
          value,
          fieldKey,
          numeric: true,
        );
      default:
        control = _buildTextInput(context, field, value, fieldKey);
    }
    final showWarning =
        field.meta.risk != AppParamRisk.low &&
            field.meta.requiresConfirm &&
            field.hasDefault &&
            value != field.defaultValue ||
        field.meta.risk != AppParamRisk.low &&
            value == true &&
            field.isBoolean ||
        riskySelected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (field.widget != 'switch') _FieldHeader(field: field),
        control,
        if (showWarning) ...<Widget>[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            field.meta.risk == AppParamRisk.high
                ? '高风险选项：保存或派发前需要再次确认'
                : '该选项需要确认后才会生效',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.error,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSwitch(AppParamField field, bool value) {
    final scheme = Theme.of(context).colorScheme;
    return SwitchListTile.adaptive(
      key: ValueKey<String>('app-param-${field.name}'),
      contentPadding: EdgeInsets.zero,
      dense: true,
      value: value,
      onChanged: widget.enabled
          ? (next) {
              final effective = widget.schema.withDefaults(widget.value);
              effective[field.name] = next;
              _emit(effective);
            }
          : null,
      title: Row(
        children: <Widget>[
          Flexible(
            child: Text(
              field.title,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
          if (field.meta.risk != AppParamRisk.low) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            _Badge(
              label: field.meta.risk == AppParamRisk.high ? '高风险' : '需确认',
              color: scheme.error,
            ),
          ],
        ],
      ),
      subtitle: field.description.isEmpty
          ? null
          : Text(
              field.description,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
    );
  }

  Widget _buildSelect(AppParamField field, String value) {
    final options = field.enumValues;
    final allowEmpty = !field.required && !field.hasDefault;
    final selected = value.isEmpty && field.hasDefault
        ? '${field.defaultValue ?? ''}'
        : value;
    final known =
        options.contains(selected) || (allowEmpty && selected.isEmpty);
    return DropdownButtonFormField<String>(
      key: ValueKey<String>('app-param-${field.name}-$selected'),
      initialValue: known ? selected : null,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: field.title,
        helperText: field.description.isEmpty ? null : field.description,
        helperMaxLines: 2,
        errorMaxLines: 2,
      ),
      items: <DropdownMenuItem<String>>[
        if (allowEmpty)
          const DropdownMenuItem<String>(value: '', child: Text('默认（不设置）')),
        for (final option in options)
          DropdownMenuItem<String>(
            value: option,
            child: Row(
              children: <Widget>[
                Flexible(child: Text(field.labelFor(option))),
                if (field.meta.riskyValues.contains(option)) ...<Widget>[
                  const SizedBox(width: AppSpacing.xs),
                  _Badge(
                    label: '高风险',
                    color: Theme.of(context).colorScheme.error,
                  ),
                ],
              ],
            ),
          ),
      ],
      onChanged: widget.enabled
          ? (next) {
              if (next == null) {
                return;
              }
              final effective = widget.schema.withDefaults(widget.value);
              if (next.isEmpty) {
                effective.remove(field.name);
              } else {
                effective[field.name] = next;
              }
              _emit(effective);
            }
          : null,
    );
  }

  Widget _buildMultiSelect(AppParamField field, List<dynamic> value) {
    final selected = value.map((item) => '$item').toSet();
    final maxItems = field.schema['maxItems'];
    final limit = maxItems is num ? maxItems.toInt() : null;
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Wrap(
          key: ValueKey<String>('app-param-${field.name}'),
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xxs,
          children: <Widget>[
            for (final option in field.enumValues)
              FilterChip(
                label: Text(field.labelFor(option)),
                selected: selected.contains(option),
                onSelected: widget.enabled
                    ? (picked) {
                        final next = <String>[
                          for (final item in field.enumValues)
                            if (item == option
                                ? picked
                                : selected.contains(item))
                              item,
                        ];
                        if (limit != null && next.length > limit) {
                          return;
                        }
                        final effective = widget.schema.withDefaults(
                          widget.value,
                        );
                        effective[field.name] = next;
                        _emit(effective);
                      }
                    : null,
              ),
          ],
        ),
        if (field.required && selected.isEmpty) ...<Widget>[
          const SizedBox(height: AppSpacing.xxs),
          Text(
            '至少选择一项',
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.error,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTextInput(
    BuildContext context,
    AppParamField field,
    Object? value,
    Key fieldKey, {
    bool numeric = false,
  }) {
    final schema = field.schema;
    final maxLength = schema['maxLength'];
    final pattern = schema['pattern'];
    final min = schema['minimum'];
    final max = schema['maximum'];
    return _ParamTextInput(
      key: fieldKey,
      label: field.title,
      description: field.description,
      initialText: value == null ? '' : '$value',
      changed: widget.enabled,
      numeric: numeric,
      maxLength: numeric || maxLength is! num ? null : maxLength.toInt(),
      min: min is num ? min.toInt() : null,
      max: max is num ? max.toInt() : null,
      pattern: pattern is String ? pattern : '',
      risk: field.meta.risk,
      required: field.required && !field.hasDefault,
      onChanged: (raw) {
        final effective = widget.schema.withDefaults(widget.value);
        final trimmed = raw.trim();
        if (trimmed.isEmpty) {
          effective.remove(field.name);
        } else if (numeric) {
          final parsed = int.tryParse(trimmed);
          if (parsed == null) {
            return;
          }
          effective[field.name] = parsed;
        } else {
          effective[field.name] = raw;
        }
        _emit(effective);
      },
    );
  }
}

class _ParamTextInput extends StatefulWidget {
  const _ParamTextInput({
    super.key,
    required this.label,
    required this.description,
    required this.initialText,
    required this.changed,
    required this.numeric,
    required this.maxLength,
    required this.min,
    required this.max,
    required this.pattern,
    required this.risk,
    required this.required,
    required this.onChanged,
  });

  final String label;
  final String description;
  final String initialText;
  final bool changed;
  final bool numeric;
  final int? maxLength;
  final int? min;
  final int? max;
  final String pattern;
  final AppParamRisk risk;
  final bool required;
  final ValueChanged<String> onChanged;

  @override
  State<_ParamTextInput> createState() => _ParamTextInputState();
}

class _ParamTextInputState extends State<_ParamTextInput> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );
  String _error = '';

  @override
  void didUpdateWidget(covariant _ParamTextInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialText != oldWidget.initialText &&
        widget.initialText != _controller.text) {
      _controller.text = widget.initialText;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _validate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return widget.required ? '必填' : '';
    }
    if (widget.numeric) {
      final parsed = int.tryParse(trimmed);
      if (parsed == null) {
        return '必须是整数';
      }
      if (widget.min != null && parsed < widget.min!) {
        return '不能小于 ${widget.min}';
      }
      if (widget.max != null && parsed > widget.max!) {
        return '不能大于 ${widget.max}';
      }
      return '';
    }
    if (widget.maxLength != null && raw.length > widget.maxLength!) {
      return '最多 ${widget.maxLength} 字';
    }
    if (widget.pattern.isNotEmpty && !RegExp(widget.pattern).hasMatch(raw)) {
      return '格式不正确';
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: _controller,
      enabled: widget.changed,
      maxLength: widget.maxLength,
      keyboardType: widget.numeric ? TextInputType.number : TextInputType.text,
      inputFormatters: widget.numeric
          ? <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly]
          : null,
      decoration: InputDecoration(
        labelText: widget.label,
        helperText: widget.description.isEmpty ? null : widget.description,
        helperMaxLines: 2,
        errorText: _error.isEmpty ? null : _error,
        errorMaxLines: 2,
        suffixText: widget.risk == AppParamRisk.high ? '高风险' : null,
      ),
      onChanged: (raw) {
        final error = _validate(raw);
        if (error != _error) {
          setState(() => _error = error);
        }
        if (error.isEmpty) {
          widget.onChanged(raw);
        }
      },
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        name,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: scheme.primary,
        ),
      ),
    );
  }
}

class _FieldHeader extends StatelessWidget {
  const _FieldHeader({required this.field});

  final AppParamField field;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
      child: Row(
        children: <Widget>[
          Flexible(
            child: Text(
              field.title,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
          ),
          if (field.meta.risk != AppParamRisk.low) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            _Badge(
              label: field.meta.risk == AppParamRisk.high ? '高风险' : '需确认',
              color: scheme.error,
            ),
          ],
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 任务指挥台/详情里的非默认参数 chips。
class AppParamChips extends StatelessWidget {
  const AppParamChips({
    super.key,
    required this.schema,
    required this.value,
    this.onEdit,
    this.emptyText,
  });

  final AppParamSchema schema;
  final Map<String, dynamic> value;
  final VoidCallback? onEdit;
  final String? emptyText;

  @override
  Widget build(BuildContext context) {
    final items = schema.nonDefaultValues(value);
    final scheme = Theme.of(context).colorScheme;
    if (items.isEmpty) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (emptyText != null)
            Text(
              emptyText!,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant,
              ),
            ),
          if (onEdit != null) ...<Widget>[
            if (emptyText != null) const SizedBox(width: AppSpacing.xs),
            TextButton.icon(
              key: const ValueKey<String>('app-param-edit'),
              onPressed: onEdit,
              icon: const Icon(Icons.tune_rounded, size: 16),
              label: const Text('参数'),
            ),
          ],
        ],
      );
    }
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xxs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        for (final item in items)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: item.field.meta.risk == AppParamRisk.high
                  ? scheme.error.withValues(alpha: 0.12)
                  : scheme.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '${item.field.title}：${item.text}',
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: item.field.meta.risk == AppParamRisk.high
                    ? scheme.error
                    : scheme.primary,
              ),
            ),
          ),
        if (onEdit != null)
          TextButton.icon(
            key: const ValueKey<String>('app-param-edit'),
            onPressed: onEdit,
            icon: const Icon(Icons.tune_rounded, size: 16),
            label: const Text('参数'),
          ),
      ],
    );
  }
}

/// 风险参数确认；返回 true 表示用户确认继续。
Future<bool> confirmAppParamRisks(
  BuildContext context,
  AppParamSchema schema,
  Map<String, dynamic> stored,
) async {
  final effective = schema.withDefaults(stored);
  final notices = schema.riskNotices(effective);
  if (notices.isEmpty) {
    return true;
  }
  final lines = <String>[
    for (final notice in notices)
      '· ${notice.field.title}：${notice.text}'
          '${notice.description.isEmpty ? '' : '（${notice.description}）'}',
  ];
  return showAppConfirm(
    context,
    title: '确认启用高风险参数',
    message:
        '以下运行参数会放宽应用的权限或保护，可能让它执行未确认的操作：\n'
        '${lines.join('\n')}\n\n确认后这些参数会随任务每次派发生效。',
    actionLabel: '确认启用',
    destructive: true,
  );
}

/// 参数编辑弹窗：返回与默认值不同的新参数表；取消返回 null。
Future<Map<String, dynamic>?> showAppParamEditorDialog(
  BuildContext context, {
  required String title,
  required AppParamSchema schema,
  required Map<String, dynamic> initialValue,
}) async {
  var draft = Map<String, dynamic>.from(initialValue);
  String error = '';
  final result = await showDialog<Map<String, dynamic>>(
    context: context,
    builder: (dialogContext) {
      return StatefulBuilder(
        builder: (context, setState) {
          final effective = schema.withDefaults(draft);
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (schema.isEmpty)
                      const Text('这个动作没有可配置的运行参数。')
                    else
                      AppParamForm(
                        schema: schema,
                        value: draft,
                        onChanged: (next) => setState(() {
                          draft = next;
                          error = '';
                        }),
                      ),
                    if (error.isNotEmpty) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        error,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => setState(() {
                  draft = <String, dynamic>{};
                  error = '';
                }),
                child: const Text('恢复默认'),
              ),
              FilledButton(
                key: const ValueKey<String>('app-param-save'),
                onPressed: () async {
                  final validation = schema.validate(effective);
                  if (validation != null) {
                    setState(() => error = validation);
                    return;
                  }
                  final confirmed = await confirmAppParamRisks(
                    dialogContext,
                    schema,
                    draft,
                  );
                  if (!confirmed || !dialogContext.mounted) {
                    return;
                  }
                  Navigator.of(dialogContext)
                      .pop(Map<String, dynamic>.from(draft));
                },
                child: const Text('保存'),
              ),
            ],
          );
        },
      );
    },
  );
  return result;
}
