import 'package:flutter/material.dart';
import 'package:lgroup_calendar_core/lgroup_calendar_core.dart';

import '../../../../core/design_tokens.dart';
import '../../../../services/calendar/workday_calendar_service.dart';

/// 以月历形式展示法定工作日数据：工作日、周末、法定节假日与调休上班。
///
/// 只读视图，数据来自 [WorkdayCalendarService]（本机数据包或周一到周五兜底）。
/// 观测点与首页卡片点击后都用它打开，避免把「工作日」压缩成一个指标文本。
class WorkdayCalendarView extends StatefulWidget {
  const WorkdayCalendarView({
    super.key,
    required this.service,
    this.initialMonth,
    this.clock,
  });

  final WorkdayCalendarService service;

  /// 首次展示的月份；默认取北京时间当月。
  final DateTime? initialMonth;

  /// 判定「今天」与默认月份用的时钟，测试可注入。
  final DateTime Function()? clock;

  @override
  State<WorkdayCalendarView> createState() => _WorkdayCalendarViewState();
}

class _WorkdayCalendarViewState extends State<WorkdayCalendarView> {
  late DateTime _month;
  DateTime? _selected;

  DateTime get _today {
    final now = (widget.clock ?? DateTime.now)();
    final wall = now.toUtc().add(beijingOffset);
    return DateTime(wall.year, wall.month, wall.day);
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.initialMonth;
    final today = _today;
    _month = initial == null
        ? DateTime(today.year, today.month)
        : DateTime(initial.year, initial.month);
    _selected = today;
  }

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final month = buildCalendarMonth(_month);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: '上个月',
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: () => _shiftMonth(-1),
            ),
            Expanded(
              child: Text(
                '${month.year} 年 ${month.month} 月',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: AppTextSizes.bodyLarge,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface,
                ),
              ),
            ),
            TextButton(
              onPressed: () => setState(() {
                final today = _today;
                _month = DateTime(today.year, today.month);
                _selected = today;
              }),
              child: const Text('今天'),
            ),
            IconButton(
              tooltip: '下个月',
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: () => _shiftMonth(1),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Row(
          children: [
            for (final label in const <String>[
              '一',
              '二',
              '三',
              '四',
              '五',
              '六',
              '日',
            ])
              Expanded(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: AppTextSizes.caption,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        for (var week = 0; week < month.cells.length ~/ 7; week++)
          Row(
            children: [
              for (var day = 0; day < 7; day++)
                Expanded(
                  child: _DayCell(
                    date: month.cells[week * 7 + day].date,
                    inMonth: month.cells[week * 7 + day].inMonth,
                    service: widget.service,
                    today: _today,
                    selected: _isSelected(month.cells[week * 7 + day].date),
                    onTap: () => setState(
                      () => _selected = month.cells[week * 7 + day].date,
                    ),
                  ),
                ),
            ],
          ),
        const SizedBox(height: AppSpacing.sm),
        _Legend(scheme: scheme),
        if (_selected case final selected?) ...[
          const SizedBox(height: AppSpacing.xs),
          _SelectedDayLine(
            date: selected,
            service: widget.service,
            today: _today,
          ),
        ],
        const SizedBox(height: AppSpacing.xs),
        Text(
          _footerText(),
          style: TextStyle(
            fontSize: AppTextSizes.caption,
            color: widget.service.usingFallback
                ? scheme.tertiary
                : scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  bool _isSelected(DateTime date) {
    final selected = _selected;
    if (selected == null) {
      return false;
    }
    return selected.year == date.year &&
        selected.month == date.month &&
        selected.day == date.day;
  }

  String _footerText() {
    final service = widget.service;
    final coverage = '数据覆盖至 ${service.coverageEnd}';
    if (service.usingFallback) {
      return '未安装法定工作日数据包，暂按周一到周五判断 · $coverage';
    }
    return '数据版本 ${service.version} · $coverage';
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.inMonth,
    required this.service,
    required this.today,
    required this.selected,
    required this.onTap,
  });

  final DateTime date;
  final bool inMonth;
  final WorkdayCalendarService service;
  final DateTime today;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kind = service.kindOnDate(date);
    final isToday =
        date.year == today.year &&
        date.month == today.month &&
        date.day == today.day;
    final background = switch (kind) {
      WorkdayDayKind.holiday => scheme.tertiaryContainer,
      WorkdayDayKind.makeupWorkday => scheme.primaryContainer,
      _ => null,
    };
    final badge = switch (kind) {
      WorkdayDayKind.holiday => '休',
      WorkdayDayKind.makeupWorkday => '班',
      _ => null,
    };
    final textColor = !inMonth
        ? scheme.onSurfaceVariant.withValues(alpha: 0.4)
        : kind == WorkdayDayKind.holiday
        ? scheme.onTertiaryContainer
        : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.all(1.5),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: isToday
                  ? scheme.primary
                  : selected
                  ? scheme.primary.withValues(alpha: 0.35)
                  : Colors.transparent,
              width: isToday ? 1.4 : 1,
            ),
          ),
          child: Stack(
            children: [
              Center(
                child: Text(
                  '${date.day}',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    // 周末没有节假日/调休标记时也稍微弱化，便于扫读。
                    fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
                    color: textColor,
                  ),
                ),
              ),
              if (badge != null)
                Positioned(
                  top: 2,
                  right: 4,
                  child: Text(
                    badge,
                    style: TextStyle(
                      fontSize: AppTextSizes.caption,
                      fontWeight: FontWeight.w700,
                      color: kind == WorkdayDayKind.holiday
                          ? scheme.tertiary
                          : scheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectedDayLine extends StatelessWidget {
  const _SelectedDayLine({
    required this.date,
    required this.service,
    required this.today,
  });

  final DateTime date;
  final WorkdayCalendarService service;
  final DateTime today;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kind = service.kindOnDate(date);
    final label = switch (kind) {
      WorkdayDayKind.workday => '工作日',
      WorkdayDayKind.restDay => '休息日',
      WorkdayDayKind.holiday => '法定节假日',
      WorkdayDayKind.makeupWorkday => '调休上班',
      null => '不在数据覆盖范围',
    };
    final isToday =
        date.year == today.year &&
        date.month == today.month &&
        date.day == today.day;
    return Text(
      '${_formatDate(date)} ${workdayWeekdayLabel(date)} · $label'
      '${isToday ? '（今天）' : ''}',
      style: TextStyle(fontSize: AppTextSizes.small, color: scheme.onSurface),
    );
  }

  static String _formatDate(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.month)}-${two(date.day)}';
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    Widget item(Color color, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      );
    }

    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: <Widget>[
        item(scheme.tertiaryContainer, '法定节假日'),
        item(scheme.primaryContainer, '调休上班'),
        item(scheme.outlineVariant, '周末休息'),
      ],
    );
  }
}

/// 打开法定工作日日历弹窗。
Future<void> showWorkdayCalendarDialog(
  BuildContext context, {
  WorkdayCalendarService? service,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) {
      final scheme = Theme.of(context).colorScheme;
      return AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.calendar_month_outlined,
              size: 20,
              color: scheme.primary,
            ),
            const SizedBox(width: 8),
            const Expanded(child: Text('中国大陆-法定工作日')),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: WorkdayCalendarView(
            service: service ?? WorkdayCalendarService.instance,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
}
