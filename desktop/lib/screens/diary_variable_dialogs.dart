import 'dart:async';

import 'package:flutter/material.dart';

import 'package:lgroup_app_kit/core/app_confirm.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/formatters.dart';
import 'package:lgroup_app_kit/data/diary_variable_repository.dart';
import 'package:lgroup_app_kit/data/diary_variables.dart';
import 'package:lgroup_app_kit/widgets/app_loading.dart';

class VariableFormResult {
  const VariableFormResult({
    required this.name,
    required this.unit,
    required this.scale,
  });

  final String name;
  final String unit;
  final int scale;
}

class VariableRecordFormResult {
  const VariableRecordFormResult({
    required this.dateKey,
    required this.deltaMicros,
    required this.note,
  });

  final String dateKey;
  final int deltaMicros;
  final String note;
}

/// 声明或编辑一个日记变量：名称、单位、小数位。
class VariableFormDialog extends StatefulWidget {
  const VariableFormDialog({
    super.key,
    this.initialVariable,
    this.title,
    this.confirmLabel,
  });

  final DiaryVariable? initialVariable;
  final String? title;
  final String? confirmLabel;

  @override
  State<VariableFormDialog> createState() => _VariableFormDialogState();
}

class _VariableFormDialogState extends State<VariableFormDialog> {
  late final TextEditingController _nameController = TextEditingController(
    text: widget.initialVariable?.name ?? '',
  );
  late final TextEditingController _unitController = TextEditingController(
    text: widget.initialVariable?.unit ?? '',
  );
  late int _scale = widget.initialVariable?.scale ?? 0;
  String? _error;

  @override
  void dispose() {
    _nameController.dispose();
    _unitController.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '变量名不能为空');
      return;
    }
    if (name.length > DiaryVariables.maxNameLength) {
      setState(() => _error = '变量名最多 ${DiaryVariables.maxNameLength} 个字');
      return;
    }
    if (name.contains(',') || name.contains(':')) {
      setState(() => _error = '变量名不能包含逗号或冒号');
      return;
    }
    Navigator.of(context).pop(
      VariableFormResult(
        name: name,
        unit: _unitController.text.trim(),
        scale: _scale,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final editing = widget.initialVariable != null;
    return AlertDialog(
      title: Text(widget.title ?? (editing ? '编辑变量' : '新建变量')),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              maxLength: DiaryVariables.maxNameLength,
              decoration: const InputDecoration(
                labelText: '变量名',
                hintText: '例如：体重、咖啡杯数',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            TextField(
              controller: _unitController,
              maxLength: 8,
              decoration: const InputDecoration(
                labelText: '单位（可选）',
                hintText: '例如：kg、杯、元',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            DropdownButtonFormField<int>(
              initialValue: _scale,
              decoration: const InputDecoration(
                labelText: '小数位',
                border: OutlineInputBorder(),
              ),
              items: [
                for (var i = 0; i <= DiaryVariables.maxScale; i++)
                  DropdownMenuItem<int>(
                    value: i,
                    child: Text(i == 0 ? '0（整数）' : '$i 位小数'),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => _scale = value);
                }
              },
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel ?? (editing ? '保存' : '创建')),
        ),
      ],
    );
  }
}

/// 记一笔变量变化：日期、增量（可正可负）、备注，并实时预览操作后的数值。
class VariableRecordDialog extends StatefulWidget {
  const VariableRecordDialog({
    super.key,
    required this.variable,
    required this.initialDateKey,
    required this.baseTotalMicros,
    this.initialDeltaText = '',
    this.initialNote = '',
    this.title,
    this.confirmLabel,
  });

  final DiaryVariable variable;
  final String initialDateKey;

  /// 应用本条增量之前的累计值（micros）。
  final int baseTotalMicros;
  final String initialDeltaText;
  final String initialNote;
  final String? title;
  final String? confirmLabel;

  @override
  State<VariableRecordDialog> createState() => _VariableRecordDialogState();
}

class _VariableRecordDialogState extends State<VariableRecordDialog> {
  late final TextEditingController _deltaController = TextEditingController(
    text: widget.initialDeltaText,
  );
  late final TextEditingController _noteController = TextEditingController(
    text: widget.initialNote,
  );
  late DateTime _date =
      DateTime.tryParse(widget.initialDateKey) ?? dateOnly(DateTime.now());
  String? _error;

  @override
  void dispose() {
    _deltaController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  int? get _deltaMicros => DiaryVariables.parseToMicros(
    _deltaController.text,
    widget.variable.scale,
  );

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) {
      setState(() => _date = dateOnly(picked));
    }
  }

  void _submit() {
    final delta = _deltaMicros;
    if (delta == null) {
      setState(
        () => _error = '请填写数字，最多 ${widget.variable.scale} 位小数（可带 +/- 号）',
      );
      return;
    }
    Navigator.of(context).pop(
      VariableRecordFormResult(
        dateKey: formatDateKey(_date),
        deltaMicros: delta,
        note: _noteController.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final variable = widget.variable;
    final delta = _deltaMicros;
    final baseText = DiaryVariables.formatMicros(
      widget.baseTotalMicros,
      variable.scale,
      unit: variable.unit,
    );
    final afterText = delta == null
        ? null
        : DiaryVariables.formatMicros(
            widget.baseTotalMicros + delta,
            variable.scale,
            unit: variable.unit,
          );
    return AlertDialog(
      title: Text(widget.title ?? '记录变量变化'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.tune_rounded, size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    variable.unit.isEmpty
                        ? variable.name
                        : '${variable.name}（${variable.unit}）',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                Text(
                  '当前 $baseText',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today_rounded, size: 15),
                    label: Text(
                      formatDateKey(_date),
                      style: const TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: _deltaController,
              autofocus: true,
              onChanged: (_) => setState(() => _error = null),
              decoration: InputDecoration(
                labelText: '变化值（可正可负）',
                hintText: widget.variable.scale == 0
                    ? '例如：2 或 -1'
                    : '例如：0.5 或 -1.20',
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            TextField(
              controller: _noteController,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: '备注（可选）',
                hintText: '为什么变化、发生了什么',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                delta == null
                    ? '输入变化值后显示操作后的数值'
                    : '本次 ${DiaryVariables.formatSignedMicros(delta, variable.scale, unit: variable.unit)}   →   操作后 $afterText',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w600,
                  color: delta == null
                      ? scheme.onSurfaceVariant
                      : scheme.primary,
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel ?? '保存'),
        ),
      ],
    );
  }
}

/// 日记变量工作区：左侧变量列表，右侧查看/管理某个变量的累计值与变化记录。
class DiaryVariablesDialog extends StatefulWidget {
  const DiaryVariablesDialog({
    super.key,
    required this.variableRepository,
    required this.recordRepository,
    required this.initialDateKey,
    this.onChanged,
  });

  final DiaryVariableRepository variableRepository;
  final DiaryVariableRecordRepository recordRepository;
  final String initialDateKey;
  final VoidCallback? onChanged;

  @override
  State<DiaryVariablesDialog> createState() => DiaryVariablesDialogState();
}

class DiaryVariablesDialogState extends State<DiaryVariablesDialog> {
  List<DiaryVariable> _variables = const [];
  Map<String, int> _totals = const {};
  String? _selectedId;
  List<DiaryVariableRecord> _records = const [];
  bool _loading = true;
  bool _loadingRecords = false;
  int _recordToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  DiaryVariable? get _selected {
    final id = _selectedId;
    if (id == null) {
      return null;
    }
    for (final variable in _variables) {
      if (variable.id == id) {
        return variable;
      }
    }
    return null;
  }

  Future<void> _reload() async {
    try {
      final variables = await widget.variableRepository.list();
      final totals = await widget.recordRepository.totalsByVariable();
      if (!mounted) {
        return;
      }
      setState(() {
        _variables = variables;
        _totals = totals;
        _loading = false;
        if (_selectedId != null &&
            !variables.any((variable) => variable.id == _selectedId)) {
          _selectedId = null;
          _records = const [];
        }
      });
      final selectedId = _selectedId;
      if (selectedId != null) {
        await _loadRecords(selectedId);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '加载日记变量失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _loading = false);
      context.showAppError('加载变量失败：$error');
    }
  }

  Future<void> _loadRecords(String variableId) async {
    final token = ++_recordToken;
    setState(() => _loadingRecords = true);
    try {
      final records = await widget.recordRepository.recordsFor(variableId);
      if (!mounted || token != _recordToken) {
        return;
      }
      setState(() {
        _records = records;
        _loadingRecords = false;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '加载变量记录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || token != _recordToken) {
        return;
      }
      setState(() => _loadingRecords = false);
      context.showAppError('加载变量记录失败：$error');
    }
  }

  void _select(String id) {
    if (_selectedId == id) {
      return;
    }
    setState(() {
      _selectedId = id;
      _records = const [];
    });
    unawaited(_loadRecords(id));
  }

  Future<void> _createVariable() async {
    final result = await showDialog<VariableFormResult>(
      context: context,
      builder: (_) => const VariableFormDialog(),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      final created = await widget.variableRepository.create(
        name: result.name,
        unit: result.unit,
        scale: result.scale,
      );
      widget.onChanged?.call();
      await _reload();
      if (!mounted) {
        return;
      }
      _select(created.id);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiaryVariable',
        '新建变量失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('新建变量失败：$error');
      }
    }
  }

  Future<void> _editVariable(DiaryVariable variable) async {
    final result = await showDialog<VariableFormResult>(
      context: context,
      builder: (_) => VariableFormDialog(initialVariable: variable),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      await widget.variableRepository.update(
        variable.id,
        name: result.name,
        unit: result.unit,
        scale: result.scale,
      );
      widget.onChanged?.call();
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiaryVariable',
        '保存变量失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存变量失败：$error');
      }
    }
  }

  Future<void> _deleteVariable(DiaryVariable variable) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除变量「${variable.name}」？',
      message: '这个变量的全部变化记录也会一并删除，且无法恢复。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await widget.variableRepository.delete(variable.id);
      widget.onChanged?.call();
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '删除变量失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除变量失败：$error');
      }
    }
  }

  Future<void> _addRecord(DiaryVariable variable) async {
    final result = await showDialog<VariableRecordFormResult>(
      context: context,
      builder: (_) => VariableRecordDialog(
        variable: variable,
        initialDateKey: widget.initialDateKey,
        baseTotalMicros: _totals[variable.id] ?? 0,
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      await widget.recordRepository.add(
        variableId: variable.id,
        dateKey: result.dateKey,
        deltaMicros: result.deltaMicros,
        note: result.note,
      );
      widget.onChanged?.call();
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '保存变量记录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存变量记录失败：$error');
      }
    }
  }

  Future<void> _editRecord(
    DiaryVariable variable,
    DiaryVariableRecord record,
  ) async {
    final total = _totals[variable.id] ?? 0;
    final result = await showDialog<VariableRecordFormResult>(
      context: context,
      builder: (_) => VariableRecordDialog(
        variable: variable,
        initialDateKey: record.dateKey,
        baseTotalMicros: total - record.deltaMicros,
        initialDeltaText: DiaryVariables.formatMicros(
          record.deltaMicros,
          variable.scale,
          unit: variable.unit,
        ),
        initialNote: record.note,
        title: '编辑变量记录',
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    try {
      await widget.recordRepository.update(
        record.id,
        dateKey: result.dateKey,
        deltaMicros: result.deltaMicros,
        note: result.note,
      );
      widget.onChanged?.call();
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '保存变量记录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('保存变量记录失败：$error');
      }
    }
  }

  Future<void> _deleteRecord(DiaryVariableRecord record) async {
    final confirmed = await showAppConfirm(
      context,
      title: '删除这条变量记录？',
      message: '删除后该变量的累计值会随之变化。',
      actionLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await widget.recordRepository.delete(record.id);
      widget.onChanged?.call();
      await _reload();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryVariable',
        '删除变量记录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppError('删除变量记录失败：$error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 120).clamp(340.0, 760.0);
    final height = (screen.height - 220).clamp(280.0, 480.0);
    return AlertDialog(
      title: const Text('日记变量'),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      content: SizedBox(
        width: width,
        height: height,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: (width * 0.36).clamp(170.0, 250.0),
              child: _buildVariablePane(context),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14),
              child: VerticalDivider(width: 1),
            ),
            Expanded(child: _buildDetailPane(context)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _buildVariablePane(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '共 ${_variables.length} 个变量',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                ),
              ),
            ),
            IconButton(
              tooltip: '新建变量',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
              icon: const Icon(Icons.add_rounded, size: 18),
              color: scheme.primary,
              onPressed: () => unawaited(_createVariable()),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Expanded(
          child: _loading
              ? const Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                )
              : _variables.isEmpty
              ? Center(
                  child: Text(
                    '还没有变量\n点右上角 + 声明一个全局变量',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: _variables.length,
                  itemBuilder: (context, index) {
                    final variable = _variables[index];
                    final selected = variable.id == _selectedId;
                    final total = _totals[variable.id] ?? 0;
                    return ListTile(
                      dense: true,
                      selected: selected,
                      contentPadding: const EdgeInsets.only(left: 4),
                      title: Text(
                        variable.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        DiaryVariables.formatMicros(
                          total,
                          variable.scale,
                          unit: variable.unit,
                        ),
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      onTap: () => _select(variable.id),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildDetailPane(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _selected;
    if (selected == null) {
      return Center(
        child: Text(
          _variables.isEmpty ? '声明变量后，这里可以记一笔并查看变化记录' : '选择一个变量查看变化记录',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: AppTextSizes.body,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
          ),
        ),
      );
    }
    final total = _totals[selected.id] ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      selected.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.title,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    Text(
                      '当前 ${DiaryVariables.formatMicros(total, selected.scale, unit: selected.unit)}',
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '编辑变量',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_outlined, size: 17),
                onPressed: () => unawaited(_editVariable(selected)),
              ),
              IconButton(
                tooltip: '删除变量',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                onPressed: () => unawaited(_deleteVariable(selected)),
              ),
              FilledButton.icon(
                onPressed: () => unawaited(_addRecord(selected)),
                icon: const Icon(Icons.add_rounded, size: 15),
                label: const Text('记一笔'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                ),
              ),
            ],
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(
          child: _loadingRecords
              ? const Center(
                  child: AppLoadingIndicator(size: AppLoadingSize.md),
                )
              : _records.isEmpty
              ? Center(
                  child: Text(
                    '这个变量还没有变化记录',
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: _records.length,
                  itemBuilder: (context, index) {
                    final record = _records[index];
                    return _buildRecordTile(context, selected, record);
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildRecordTile(
    BuildContext context,
    DiaryVariable variable,
    DiaryVariableRecord record,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final positive = record.deltaMicros > 0;
    final deltaColor = record.deltaMicros == 0
        ? scheme.onSurfaceVariant
        : positive
        ? scheme.primary
        : scheme.error;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.only(left: 4, right: 0),
      leading: Icon(
        record.deltaMicros >= 0
            ? Icons.trending_up_rounded
            : Icons.trending_down_rounded,
        size: 18,
        color: deltaColor,
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              '${DiaryVariables.formatSignedMicros(record.deltaMicros, variable.scale, unit: variable.unit)}   →   ${DiaryVariables.formatMicros(record.totalAfterMicros, variable.scale, unit: variable.unit)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.body,
                fontWeight: FontWeight.w600,
                color: deltaColor,
              ),
            ),
          ),
          Text(
            record.dateKey,
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
      subtitle: record.note.isEmpty ? null : Text(record.note),
      onTap: () => unawaited(_editRecord(variable, record)),
      trailing: IconButton(
        tooltip: '删除记录',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.delete_outline_rounded, size: 16),
        onPressed: () => unawaited(_deleteRecord(record)),
      ),
    );
  }
}
