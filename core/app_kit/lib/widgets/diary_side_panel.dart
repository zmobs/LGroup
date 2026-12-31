import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/file_icons.dart';
import '../core/formatters.dart';
import '../models/diary_library_reference.dart';
import '../models/diary_reminder.dart';
import 'month_calendar.dart';
import '../core/design_tokens.dart';

class DiarySidePanel extends StatelessWidget {
  const DiarySidePanel({
    super.key,
    required this.month,
    required this.selectedDate,
    required this.today,
    required this.entryDates,
    required this.reminderDates,
    required this.loading,
    required this.onSelectDate,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onAddFiles,
    required this.onGoToday,
    this.libraryReferences = const <DiaryLibraryReference>[],
    this.onOpenLibraryReference,
    this.onRemoveLibraryReference,
    this.onPickFromLibrary,
    this.reminders = const <DiaryReminder>[],
    this.onAddReminder,
    this.onOpenReminder,
    this.onDeleteReminder,
    this.busy = false,
  });

  final DateTime month;
  final DateTime selectedDate;

  /// 当天日期，由页面注入（便于测试固定时间），用于判断按钮是否置灰。
  final DateTime today;
  final Set<String> entryDates;
  final Set<String> reminderDates;
  final bool loading;
  final ValueChanged<DateTime> onSelectDate;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;

  /// 选择本地文件导入资料库并插入引用。
  final VoidCallback onAddFiles;
  final VoidCallback onGoToday;

  /// 资料库引用：正文是唯一真相，这里只是同一天引用的导航视图。
  final List<DiaryLibraryReference> libraryReferences;
  final ValueChanged<DiaryLibraryReference>? onOpenLibraryReference;
  final ValueChanged<DiaryLibraryReference>? onRemoveLibraryReference;
  final VoidCallback? onPickFromLibrary;

  /// 绑定在当前日记页的提醒，一页可以有多条。
  final List<DiaryReminder> reminders;
  final VoidCallback? onAddReminder;
  final ValueChanged<DiaryReminder>? onOpenReminder;
  final ValueChanged<DiaryReminder>? onDeleteReminder;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.maxHeight;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: SizedBox(
                    width: double.infinity,
                    child: Tooltip(
                      message: isSameDay(selectedDate, today)
                          ? '当前就是当天'
                          : '一键回到当天',
                      child: FilledButton.icon(
                        onPressed: isSameDay(selectedDate, today)
                            ? null
                            : onGoToday,
                        icon: const Icon(Icons.today_rounded, size: 17),
                        label: Text(
                          '回到今天：${formatChineseDate(today)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          minimumSize: const Size(0, 40),
                        ),
                      ),
                    ),
                  ),
                ),
                MonthCalendar(
                  month: month,
                  selectedDate: selectedDate,
                  entryDates: entryDates,
                  reminderDates: reminderDates,
                  onSelectDate: onSelectDate,
                  onPreviousMonth: onPreviousMonth,
                  onNextMonth: onNextMonth,
                ),
                _buildReferenceSection(scheme, available: available),
                _buildReminderSection(scheme, available: available),
              ],
            ),
          );
        },
      ),
    );
  }

  /// 引用区：正文里当天引用的资料库文件，按可用高度给一个有界列表。
  ///
  /// 这里只是导航视图——引用行本身在 Markdown 里，删除只改正文，不动文件。
  Widget _buildReferenceSection(
    ColorScheme scheme, {
    required double available,
  }) {
    final totalCount = libraryReferences.length;
    final listHeight = totalCount == 0
        ? 0.0
        : math
              .min(
                totalCount * 58.0,
                math.min(
                  (available * 0.26).clamp(80.0, 150.0).toDouble(),
                  math.max(64.0, available - 250),
                ),
              )
              .toDouble();
    return _CollapsibleSection(
      header: Row(
        children: [
          Icon(Icons.link_rounded, size: 15, color: scheme.primary),
          const SizedBox(width: 6),
          Text(
            '引用',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          if (totalCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                '$totalCount',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '文件都在资料库',
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
          ),
        ],
      ),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onPickFromLibrary != null)
            IconButton(
              tooltip: '从资料库引用',
              onPressed: busy || loading ? null : onPickFromLibrary,
              icon: const Icon(Icons.library_add_outlined, size: 17),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            ),
          IconButton(
            onPressed: busy || loading ? null : onAddFiles,
            tooltip: '导入文件到资料库并引用',
            style: IconButton.styleFrom(
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: busy
                ? const AppLoadingIndicator(strokeWidth: 2)
                : const Icon(Icons.add_rounded, size: 18),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          if (totalCount == 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '这一天还没有引用，点击右上角 + 导入文件',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                ),
              ),
            )
          else
            SizedBox(
              height: listHeight,
              child: ListView.separated(
                key: const ValueKey('diary-reference-list'),
                padding: EdgeInsets.zero,
                itemCount: totalCount,
                separatorBuilder: (context, index) => const SizedBox(height: 6),
                itemBuilder: (context, index) =>
                    _buildLibraryReferenceRow(scheme, libraryReferences[index]),
              ),
            ),
        ],
      ),
    );
  }

  /// 提醒区：挂在当前日记页下的提醒，允许一页多条。
  Widget _buildReminderSection(
    ColorScheme scheme, {
    required double available,
  }) {
    final totalCount = reminders.length;
    final listHeight = totalCount == 0
        ? 0.0
        : math
              .min(
                totalCount * 50.0,
                math.min(
                  (available * 0.22).clamp(80.0, 140.0).toDouble(),
                  math.max(64.0, available - 320),
                ),
              )
              .toDouble();
    return _CollapsibleSection(
      header: Row(
        children: [
          Icon(Icons.alarm_rounded, size: 15, color: scheme.tertiary),
          const SizedBox(width: 6),
          Text(
            '提醒',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          if (totalCount > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.tertiary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                '$totalCount',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  fontWeight: FontWeight.w700,
                  color: scheme.tertiary,
                ),
              ),
            ),
          ],
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '挂在当前这一页',
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: AppTextSizes.caption,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
              ),
            ),
          ),
        ],
      ),
      actions: onAddReminder == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '新增提醒',
                  onPressed: busy || loading ? null : onAddReminder,
                  icon: const Icon(Icons.add_alarm_rounded, size: 18),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                ),
              ],
            ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          if (totalCount == 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '这一页还没有提醒，点击右上角 + 添加',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                ),
              ),
            )
          else
            SizedBox(
              height: listHeight,
              child: ListView.separated(
                key: const ValueKey('diary-reminder-list'),
                padding: EdgeInsets.zero,
                itemCount: totalCount,
                separatorBuilder: (context, index) => const SizedBox(height: 6),
                itemBuilder: (context, index) =>
                    _buildReminderRow(scheme, reminders[index]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReminderRow(ColorScheme scheme, DiaryReminder reminder) {
    final scheduled = reminder.scheduledAt;
    final timeText =
        '${scheduled.month}月${scheduled.day}日 '
        '${twoDigits(scheduled.hour)}:${twoDigits(scheduled.minute)}';
    final statusText = reminder.isDone
        ? '已完成'
        : (reminder.isNotified ? '待确认' : '待提醒');
    return Material(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpenReminder == null ? null : () => onOpenReminder!(reminder),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 7, 2, 7),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: scheme.tertiary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Icon(
                  reminder.isDone
                      ? Icons.alarm_on_rounded
                      : Icons.alarm_rounded,
                  size: 15,
                  color: scheme.tertiary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      reminder.message,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: reminder.isDone
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$timeText · $statusText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                iconSize: 17,
                padding: EdgeInsets.zero,
                onSelected: (value) {
                  if (value == 'edit') {
                    onOpenReminder?.call(reminder);
                  } else if (value == 'delete') {
                    onDeleteReminder?.call(reminder);
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'edit', child: Text('编辑')),
                  PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLibraryReferenceRow(
    ColorScheme scheme,
    DiaryLibraryReference reference,
  ) {
    final item = reference.item;
    final subtitle = [
      item == null ? '文件缺失' : item.bucket.label,
      if (reference.sizeBytes > 0) formatBytes(reference.sizeBytes),
    ].join(' · ');
    return _buildFileRow(
      scheme: scheme,
      icon: attachmentIconFor(item?.fileName ?? reference.label),
      name: reference.displayName,
      subtitle: subtitle,
      onOpen: onOpenLibraryReference == null
          ? null
          : () => onOpenLibraryReference!(reference),
      onDelete: onRemoveLibraryReference == null
          ? null
          : () => onRemoveLibraryReference!(reference),
      deleteLabel: '移除引用',
    );
  }

  Widget _buildFileRow({
    required ColorScheme scheme,
    required IconData icon,
    required String name,
    required String subtitle,
    required VoidCallback? onOpen,
    required VoidCallback? onDelete,
    String deleteLabel = '删除',
  }) {
    return Material(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 7, 2, 7),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.09),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Icon(icon, size: 15, color: scheme.primary),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.65),
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '更多操作',
                iconSize: 17,
                padding: EdgeInsets.zero,
                onSelected: (value) {
                  if (value == 'open') {
                    onOpen?.call();
                  } else if (value == 'delete') {
                    onDelete?.call();
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(value: 'open', child: const Text('打开')),
                  PopupMenuItem(value: 'delete', child: Text(deleteLabel)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 侧栏分区：点击标题行折叠/展开，动作按钮保持常驻。
class _CollapsibleSection extends StatefulWidget {
  const _CollapsibleSection({
    required this.header,
    required this.body,
    this.actions,
  });

  final Widget header;
  final Widget body;
  final Widget? actions;

  @override
  State<_CollapsibleSection> createState() => _CollapsibleSectionState();
}

class _CollapsibleSectionState extends State<_CollapsibleSection> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      Expanded(child: widget.header),
                      const SizedBox(width: 2),
                      Icon(
                        _expanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (widget.actions != null) ...[
              const SizedBox(width: 4),
              widget.actions!,
            ],
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          clipBehavior: Clip.antiAlias,
          child: _expanded ? widget.body : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
