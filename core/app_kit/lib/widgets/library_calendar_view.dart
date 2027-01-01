import 'package:flutter/material.dart';

import '../core/app_text_styles.dart';
import '../core/design_tokens.dart';
import '../core/formatters.dart';
import '../models/library_item.dart';
import '../services/library/library_reference_index.dart';
import 'empty_state.dart';
import 'library_reference_day_list.dart';
import 'month_calendar.dart';

/// 「按日历看」视窗：月历 + 选中日期被日记引用的文件（跨类型，只读）。
///
/// 数据来自 [LibraryReferenceIndex]：有引用的日期在月历上打点，选中某天列出
/// 当天被引用的条目；同一条目在一天里只出现一次（引用篇数在副标题里）。
class LibraryCalendarView extends StatefulWidget {
  const LibraryCalendarView({
    super.key,
    required this.items,
    required this.references,
    required this.onOpen,
    required this.onReveal,
  });

  final List<LibraryItem> items;
  final LibraryReferenceIndex references;
  final ValueChanged<LibraryItem> onOpen;
  final ValueChanged<LibraryItem> onReveal;

  @override
  State<LibraryCalendarView> createState() => _LibraryCalendarViewState();
}

class _LibraryCalendarViewState extends State<LibraryCalendarView> {
  late DateTime _selectedDate;
  late DateTime _month;

  @override
  void initState() {
    super.initState();
    _resetToDefaultDate();
  }

  @override
  void didUpdateWidget(covariant LibraryCalendarView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.references.referencedDates.isEmpty &&
        widget.references.referencedDates.isNotEmpty) {
      _resetToDefaultDate();
    }
  }

  /// 默认选中最近一个有引用的日期；没有引用时选今天。
  void _resetToDefaultDate() {
    final dates = widget.references.referencedDates.toList()..sort();
    DateTime picked = DateTime.now();
    if (dates.isNotEmpty) {
      final latest = DateTime.tryParse(dates.last);
      if (latest != null) {
        picked = latest;
      }
    }
    final day = DateTime(picked.year, picked.month, picked.day);
    _selectedDate = day;
    _month = DateTime(day.year, day.month, 1);
  }

  void _selectDate(DateTime date) {
    setState(() {
      _selectedDate = DateTime(date.year, date.month, date.day);
      _month = DateTime(date.year, date.month, 1);
    });
  }

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta, 1);
    });
  }

  List<LibraryItem> _itemsOnSelectedDate() {
    final ids = widget.references.itemIdsByDate()[formatDateKey(_selectedDate)];
    if (ids == null || ids.isEmpty) {
      return const <LibraryItem>[];
    }
    final wanted = ids.toSet();
    final result = <LibraryItem>[
      for (final item in widget.items)
        if (wanted.contains(item.id)) item,
    ]..sort((a, b) => a.fileName.compareTo(b.fileName));
    return result;
  }

  Widget _buildCalendar() {
    return MonthCalendar(
      month: _month,
      selectedDate: _selectedDate,
      entryDates: widget.references.referencedDates,
      reminderDates: const <String>{},
      onSelectDate: _selectDate,
      onPreviousMonth: () => _shiftMonth(-1),
      onNextMonth: () => _shiftMonth(1),
    );
  }

  Widget _buildDayHeader(ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        '${_selectedDate.year} 年 ${_selectedDate.month} 月 ${_selectedDate.day} 日',
        style: AppTextStyles.bodyStrong(
          scheme,
        ).copyWith(fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _buildDayRows(List<LibraryItem> dayItems, ColorScheme scheme) {
    if (dayItems.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Text('这一天没有引用资料库文件', style: AppTextStyles.bodyMuted(scheme)),
      );
    }
    return LibraryReferenceDayList(
      items: dayItems,
      references: widget.references,
      onOpen: widget.onOpen,
      onReveal: widget.onReveal,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.references.referencedDates.isEmpty) {
      return const EmptyState(
        icon: Icons.calendar_month_outlined,
        title: '日记里还没有引用资料库文件',
        message: '在日记里用「从资料库引用」插入文件后，这里会按日期汇总被引用的条目。',
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final dayItems = _itemsOnSelectedDate();
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 340,
                child: SingleChildScrollView(child: _buildCalendar()),
              ),
              const SizedBox(width: AppSpacing.lg),
              VerticalDivider(
                width: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.4),
              ),
              const SizedBox(width: AppSpacing.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildDayHeader(scheme),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: _buildDayRows(dayItems, scheme),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          children: [
            _buildCalendar(),
            const SizedBox(height: AppSpacing.md),
            _buildDayHeader(scheme),
            _buildDayRows(dayItems, scheme),
          ],
        );
      },
    );
  }
}
