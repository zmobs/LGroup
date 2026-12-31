import 'package:flutter/material.dart';

import '../core/design_tokens.dart';
import '../data/diary_variables.dart';

/// 日记界面里的「当日变量变化」专用展示条。
///
/// 变量是全局声明的，这里只展示选中日期发生的变化记录：每条显示增量、
/// 操作后的数值与备注，点可编辑；头部提供「记一笔」和变量管理入口。
class DiaryVariableChangesBar extends StatelessWidget {
  const DiaryVariableChangesBar({
    super.key,
    required this.dateKey,
    required this.variables,
    required this.records,
    required this.onAdd,
    required this.onOpenVariables,
    this.onEditRecord,
  });

  final String dateKey;
  final List<DiaryVariable> variables;
  final List<DiaryVariableRecord> records;
  final VoidCallback onAdd;
  final VoidCallback onOpenVariables;
  final ValueChanged<DiaryVariableRecord>? onEditRecord;

  @override
  Widget build(BuildContext context) {
    if (variables.isEmpty) {
      return const SizedBox.shrink();
    }
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.22),
        border: Border(
          top: BorderSide(color: scheme.primary.withValues(alpha: 0.18)),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.tune_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                '当日变量变化',
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  records.isEmpty
                      ? '当天还没有记录变量变化'
                      : '$dateKey · ${records.length} 条',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                  ),
                ),
              ),
              TextButton(
                onPressed: onOpenVariables,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: scheme.onSurfaceVariant,
                ),
                child: const Text('管理变量'),
              ),
              TextButton.icon(
                onPressed: onAdd,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.add_rounded, size: 14),
                label: const Text('记一笔'),
              ),
            ],
          ),
          if (records.isNotEmpty) ...[
            const SizedBox(height: 4),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final record in records) ...[
                    _RecordChip(
                      record: record,
                      onTap: onEditRecord == null
                          ? null
                          : () => onEditRecord!(record),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _RecordChip extends StatelessWidget {
  const _RecordChip({required this.record, required this.onTap});

  final DiaryVariableRecord record;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final positive = record.deltaMicros > 0;
    final deltaColor = record.deltaMicros == 0
        ? scheme.onSurfaceVariant
        : positive
        ? scheme.primary
        : scheme.error;
    final deltaText = DiaryVariables.formatSignedMicros(
      record.deltaMicros,
      record.scale,
      unit: record.unit,
    );
    final afterText = DiaryVariables.formatMicros(
      record.totalAfterMicros,
      record.scale,
      unit: record.unit,
    );
    return Tooltip(
      message: record.note.isEmpty ? '点击编辑这条记录' : record.note,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadii.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: Border.all(color: deltaColor.withValues(alpha: 0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                record.variableName,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                deltaText,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  fontWeight: FontWeight.w700,
                  color: deltaColor,
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '→ $afterText',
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
