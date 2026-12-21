import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../core/design_tokens.dart';

class MonthCalendar extends StatelessWidget {
  const MonthCalendar({
    super.key,
    required this.month,
    required this.selectedDate,
    required this.entryDates,
    this.reminderDates = const {},
    required this.onSelectDate,
    required this.onPreviousMonth,
    required this.onNextMonth,
  });

  final DateTime month;
  final DateTime selectedDate;
  final Set<String> entryDates;
  final Set<String> reminderDates;
  final ValueChanged<DateTime> onSelectDate;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final firstDay = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = firstDay.weekday - 1;
    final totalCells = ((leading + daysInMonth + 6) ~/ 7) * 7;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${month.year} 年 ${month.month} 月',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.titleLarge,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            _MonthArrow(
              icon: Icons.chevron_left_rounded,
              tooltip: '上个月',
              onTap: onPreviousMonth,
            ),
            const SizedBox(width: 4),
            _MonthArrow(
              icon: Icons.chevron_right_rounded,
              tooltip: '下个月',
              onTap: onNextMonth,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            for (final label in const ['一', '二', '三', '四', '五', '六', '日'])
              Expanded(
                child: Center(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: EdgeInsets.zero,
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 7,
            childAspectRatio: 1.35,
            mainAxisSpacing: 2,
            crossAxisSpacing: 2,
          ),
          itemCount: totalCells,
          itemBuilder: (context, index) {
            final dayNumber = index - leading + 1;
            if (dayNumber < 1 || dayNumber > daysInMonth) {
              return const SizedBox.shrink();
            }
            return _DayCell(
              date: DateTime(month.year, month.month, dayNumber),
              selectedDate: selectedDate,
              entryDates: entryDates,
              reminderDates: reminderDates,
              onTap: onSelectDate,
            );
          },
        ),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.selectedDate,
    required this.entryDates,
    required this.reminderDates,
    required this.onTap,
  });

  final DateTime date;
  final DateTime selectedDate;
  final Set<String> entryDates;
  final Set<String> reminderDates;
  final ValueChanged<DateTime> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isSelected = isSameDay(date, selectedDate);
    final isToday = isSameDay(date, DateTime.now());
    final dateKey = formatDateKey(date);
    final hasEntry = entryDates.contains(dateKey);
    final hasReminder = reminderDates.contains(dateKey);

    final backgroundColor = isSelected
        ? scheme.primary
        : isToday
        ? scheme.primaryContainer.withValues(alpha: 0.6)
        : Colors.transparent;
    final textColor = isSelected
        ? scheme.onPrimary
        : isToday
        ? scheme.primary
        : scheme.onSurface;

    return Padding(
      padding: const EdgeInsets.all(1.5),
      child: Material(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onTap(date),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(
                '${date.day}',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  fontWeight: isSelected || isToday
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: textColor,
                ),
              ),
              if (hasEntry || hasReminder)
                Positioned(
                  bottom: 5,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (hasEntry)
                        _Dot(
                          color: isSelected ? scheme.onPrimary : scheme.primary,
                        ),
                      if (hasEntry && hasReminder) const SizedBox(width: 3),
                      if (hasReminder)
                        _Dot(
                          color: isSelected
                              ? scheme.onPrimary
                              : scheme.tertiary,
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 4,
      height: 4,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }
}

class _MonthArrow extends StatelessWidget {
  const _MonthArrow({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: tooltip,
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(4),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}
