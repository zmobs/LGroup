import 'package:flutter/foundation.dart';

import '../models/diary_library_reference.dart';
import '../models/diary_reminder.dart';

/// 右栏日历要渲染的一份只读快照 + 操作回调。
///
/// 日历的数据源在 [DiaryPageState]，右栏只负责渲染；页面把状态写进
/// [DiaryCalendarController]，右栏监听控制器重建。
class DiaryCalendarState {
  const DiaryCalendarState({
    required this.owner,
    required this.month,
    required this.selectedDate,
    required this.today,
    required this.entryDates,
    required this.reminderDates,
    required this.loading,
    required this.busy,
    required this.libraryReferences,
    required this.onSelectDate,
    required this.onPreviousMonth,
    required this.onNextMonth,
    required this.onAddFiles,
    required this.onGoToday,
    required this.onOpenLibraryReference,
    required this.onRemoveLibraryReference,
    required this.onPickFromLibrary,
    this.reminders = const <DiaryReminder>[],
    this.onAddReminder,
    this.onOpenReminder,
    this.onDeleteReminder,
  });

  /// 写入这份快照的页面实例；多日记标签切换时靠它区分谁在驱动日历。
  final Object owner;
  final DateTime month;
  final DateTime selectedDate;
  final DateTime today;
  final Set<String> entryDates;
  final Set<String> reminderDates;
  final bool loading;
  final bool busy;
  final List<DiaryLibraryReference> libraryReferences;
  final ValueChanged<DateTime> onSelectDate;
  final VoidCallback onPreviousMonth;
  final VoidCallback onNextMonth;
  final VoidCallback onAddFiles;
  final VoidCallback onGoToday;
  final ValueChanged<DiaryLibraryReference> onOpenLibraryReference;
  final ValueChanged<DiaryLibraryReference> onRemoveLibraryReference;
  final VoidCallback onPickFromLibrary;
  final List<DiaryReminder> reminders;
  final VoidCallback? onAddReminder;
  final ValueChanged<DiaryReminder>? onOpenReminder;
  final ValueChanged<DiaryReminder>? onDeleteReminder;

  bool sameAs(DiaryCalendarState other) {
    return identical(owner, other.owner) &&
        month == other.month &&
        selectedDate == other.selectedDate &&
        today == other.today &&
        setEquals(entryDates, other.entryDates) &&
        setEquals(reminderDates, other.reminderDates) &&
        loading == other.loading &&
        busy == other.busy &&
        identical(libraryReferences, other.libraryReferences) &&
        _sameReminders(reminders, other.reminders);
  }

  static bool _sameReminders(List<DiaryReminder> a, List<DiaryReminder> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      final left = a[i];
      final right = b[i];
      if (left.id != right.id ||
          left.message != right.message ||
          left.scheduledAt != right.scheduledAt ||
          left.status != right.status ||
          left.notifiedAt != right.notifiedAt) {
        return false;
      }
    }
    return true;
  }
}

/// 主壳持有、日记页写入、右栏读取的日历控制器。
class DiaryCalendarController extends ChangeNotifier {
  DiaryCalendarState? _state;

  DiaryCalendarState? get state => _state;

  /// 只在内容真的变化时通知，避免在页面 build 后的回调里反复触发右栏重建。
  void update(DiaryCalendarState state) {
    final current = _state;
    if (current != null && current.sameAs(state)) {
      return;
    }
    _state = state;
    notifyListeners();
  }

  void clear() {
    if (_state == null) {
      return;
    }
    _state = null;
    notifyListeners();
  }
}
