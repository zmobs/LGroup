import 'package:flutter/material.dart';

import '../core/app_feedback.dart';
import '../core/design_tokens.dart';
import '../data/diary_topic_repository.dart';
import '../data/diary_topic_variables.dart';

/// 主题编辑的结果：名称、说明与变量定义。
class DiaryTopicEditResult {
  const DiaryTopicEditResult({
    required this.name,
    required this.description,
    required this.variables,
    this.variableRenames = const {},
  });

  final String name;
  final String description;
  final List<TopicVariable> variables;

  /// 变量改名映射（旧名 → 新名）。调用方要据此重写进展里的 `deltas` 键。
  final Map<String, String> variableRenames;
}

/// 主题本身的编辑面板：名称、说明、变量定义。
///
/// 主题是数据库记录，不占用碎片文件，所以它有自己的对话框，而不是复用
/// 碎片编辑弹窗（见 doc/diary-topic-entity.md）。对话框只收集输入，
/// 校验与落库由调用方通过 [DiaryTopicRepository] 完成。
class DiaryTopicEditDialog extends StatefulWidget {
  const DiaryTopicEditDialog({
    super.key,
    required this.topic,
    this.variables = const [],
  });

  final DiaryTopic topic;

  /// 已有的变量定义，按展示顺序传入。
  final List<TopicVariable> variables;

  @override
  State<DiaryTopicEditDialog> createState() => _DiaryTopicEditDialogState();
}

class _DiaryTopicEditDialogState extends State<DiaryTopicEditDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.topic.name,
  );
  late final TextEditingController _descriptionController =
      TextEditingController(text: widget.topic.description);
  late final List<_VariableDraft> _variables = [
    for (final variable in widget.variables) _VariableDraft.from(variable),
  ];

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    for (final draft in _variables) {
      draft.dispose();
    }
    super.dispose();
  }

  void _addVariable() {
    if (_variables.length >= TopicVariables.maxVariables) {
      return;
    }
    setState(() => _variables.add(_VariableDraft.empty()));
  }

  void _removeVariable(int index) {
    setState(() {
      _variables.removeAt(index).dispose();
    });
  }

  void _submit() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      context.showAppError('主题名不能为空');
      return;
    }

    final parsed = <TopicVariable>[];
    final seen = <String>{};
    final renames = <String, String>{};
    for (final draft in _variables) {
      final variableName = draft.name.text.trim();
      final unit = draft.unit.text.trim();
      if (variableName.isEmpty) {
        // 只填了单位没填名字：视为半成品，明确提示而不是静默丢弃。
        if (unit.isNotEmpty) {
          context.showAppError('变量名不能为空');
          return;
        }
        continue;
      }
      final variable = TopicVariable(
        id: draft.originalId ?? '',
        name: variableName,
        unit: unit,
        scale: draft.scale,
      );
      if (!variable.isValid) {
        context.showAppError('变量「$variableName」不合法：名称不能含冒号或逗号，小数位 0..4');
        return;
      }
      if (!seen.add(variable.name)) {
        context.showAppError('变量名重复：${variable.name}');
        return;
      }
      final originalName = draft.originalName;
      if (originalName != null && originalName != variable.name) {
        renames[originalName] = variable.name;
      }
      parsed.add(variable);
    }

    Navigator.of(context).pop(
      DiaryTopicEditResult(
        name: name,
        description: _descriptionController.text.trim(),
        variables: parsed,
        variableRenames: renames,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('编辑主题'),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      content: SizedBox(
        width: 460,
        height: 440,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _nameController,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '名称',
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _descriptionController,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: '说明（可选）',
                  alignLabelWithHint: true,
                  isDense: true,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '主题变量',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _variables.length >= TopicVariables.maxVariables
                        ? null
                        : _addVariable,
                    icon: const Icon(Icons.add_rounded, size: 16),
                    label: const Text('添加变量'),
                  ),
                ],
              ),
              Text(
                '名称:单位:小数位；进展里按名称记录增量，单位可留空。最多 '
                '${TopicVariables.maxVariables} 个。',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              if (_variables.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Text(
                    '还没有变量。不需要计量时可以不建。',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                )
              else
                for (var i = 0; i < _variables.length; i++)
                  _buildVariableRow(i, scheme),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }

  Widget _buildVariableRow(int index, ColorScheme scheme) {
    final draft = _variables[index];
    return Padding(
      key: ValueKey(draft),
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: draft.name,
              decoration: const InputDecoration(
                labelText: '变量名',
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            flex: 2,
            child: TextField(
              controller: draft.unit,
              decoration: const InputDecoration(labelText: '单位', isDense: true),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 76,
            child: DropdownButtonFormField<int>(
              initialValue: draft.scale,
              decoration: const InputDecoration(
                labelText: '小数位',
                isDense: true,
              ),
              items: [
                for (var scale = 0; scale <= 4; scale++)
                  DropdownMenuItem(value: scale, child: Text('$scale')),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => draft.scale = value);
                }
              },
            ),
          ),
          IconButton(
            tooltip: '删除变量',
            onPressed: () => _removeVariable(index),
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: scheme.error,
            ),
          ),
        ],
      ),
    );
  }
}

/// 一行变量的可编辑状态；控制器随行创建、随行销毁。
class _VariableDraft {
  _VariableDraft({
    required this.name,
    required this.unit,
    required this.scale,
    this.originalId,
    this.originalName,
  });

  factory _VariableDraft.from(TopicVariable variable) {
    return _VariableDraft(
      name: TextEditingController(text: variable.name),
      unit: TextEditingController(text: variable.unit),
      scale: variable.scale,
      originalId: variable.id,
      originalName: variable.name,
    );
  }

  factory _VariableDraft.empty() {
    return _VariableDraft(
      name: TextEditingController(),
      unit: TextEditingController(),
      scale: 0,
    );
  }

  final TextEditingController name;
  final TextEditingController unit;
  int scale;

  /// 打开面板时的稳定 id；新加的变量为 null。用于保留 id、识别改名。
  final String? originalId;

  /// 打开面板时的变量名；新加的变量为 null。用于识别"改名"并联动进展。
  final String? originalName;

  void dispose() {
    name.dispose();
    unit.dispose();
  }
}
