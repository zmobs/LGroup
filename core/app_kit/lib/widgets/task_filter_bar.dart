import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../models/task_record.dart';

/// 「已完成」段内的终态细筛：判定一条已结束记录是否命中筛选。
///
/// 进行中 / 计划中已经是各自独立的分区，不再走这里；这里只在已完成段内按
/// 成功 / 失败 / 超时 / 已取消 / 已跳过 进一步收窄。[filter] 为 null 表示全部终态。
bool matchesFinishedFilter(TaskRecord record, TaskStatus? filter) {
  if (filter == null) {
    return true;
  }
  return record.status == filter;
}

/// 任务记录「已完成」段的终态筛选条。
class TaskFilterBar extends StatelessWidget {
  const TaskFilterBar({
    super.key,
    required this.records,
    required this.filter,
    required this.onChanged,
  });

  /// 已完成段的全部记录，用于计算各终态的计数。
  final List<TaskRecord> records;
  final TaskStatus? filter;
  final ValueChanged<TaskStatus?> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget chip(String label, TaskStatus? value) {
      final selected = filter == value;
      final count = records
          .where((record) => matchesFinishedFilter(record, value))
          .length;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(count == 0 ? label : '$label $count'),
          selected: selected,
          showCheckmark: false,
          labelStyle: TextStyle(
            fontSize: AppTextSizes.body,
            color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
          selectedColor: scheme.primary,
          backgroundColor: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
          side: BorderSide(
            color: selected
                ? scheme.primary
                : scheme.outlineVariant.withValues(alpha: 0.5),
          ),
          onSelected: (_) => onChanged(value),
        ),
      );
    }

    return Wrap(
      children: [
        chip('全部', null),
        chip('成功', TaskStatus.succeeded),
        chip('失败', TaskStatus.failed),
        chip('超时', TaskStatus.timeout),
        chip('已取消', TaskStatus.cancelled),
        chip('已跳过', TaskStatus.skipped),
      ],
    );
  }
}
