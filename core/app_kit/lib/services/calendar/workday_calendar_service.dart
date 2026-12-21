import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_calendar_core/dobuilder_calendar_core.dart';
import 'package:flutter/foundation.dart';

import '../../core/app_logger.dart';

/// 法定工作日数据的本机容器。
///
/// 数据包由官方公告整理后下发，放在 `<数据目录>/calendar/cn_workdays.json`；
/// 文件不存在或损坏时退回「周一至周五」并标记 `weekday-fallback`，不阻断
/// 日历规则运行，但界面会显示数据版本与覆盖截止日。
class WorkdayCalendarService extends ChangeNotifier {
  WorkdayCalendarService();

  static final WorkdayCalendarService instance = WorkdayCalendarService();

  static const String sourceId = 'builtin.workday.calendar';
  static const String fileName = 'cn_workdays.json';
  static const String _tag = 'WorkdayCalendar';

  Directory? _dataDirectory;
  HolidayDataSet _data = HolidayDataSet.weekdayFallback();
  bool _loaded = false;
  String? _loadError;

  HolidayDataSet get data => _data;

  String? get loadError => _loadError;

  bool get loaded => _loaded;

  bool get usingFallback => _data.version == 'weekday-fallback';

  Future<void> configure(Directory directory) async {
    _dataDirectory = directory;
    await reload();
  }

  Future<void> reload() async {
    final directory = _dataDirectory;
    if (directory == null) {
      _loaded = true;
      notifyListeners();
      return;
    }
    final file = File(
      '${directory.path}${Platform.pathSeparator}calendar'
      '${Platform.pathSeparator}$fileName',
    );
    if (!await file.exists()) {
      _data = HolidayDataSet.weekdayFallback();
      _loadError = '未安装法定工作日数据包，暂按周一至周五判断';
      _loaded = true;
      notifyListeners();
      return;
    }
    try {
      final parsed = HolidayDataSet.fromJson(
        jsonDecode(await file.readAsString()),
      );
      if (parsed == null) {
        throw const FormatException('工作日数据包字段不完整');
      }
      _data = parsed;
      _loadError = null;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取法定工作日数据失败，继续使用旧数据',
        error: error,
        stackTrace: stackTrace,
      );
      _loadError = '$error';
    }
    _loaded = true;
    notifyListeners();
  }

  bool isWorkday(DateTime instant) => _data.isWorkday(instant);

  String get todayKey => beijingDateKey(DateTime.now());

  /// 下一个放假日；数据包没有放假日时返回 null。
  String? get nextHoliday {
    final today = todayKey;
    String? next;
    for (final key in _data.holidays) {
      if (key.compareTo(today) < 0) {
        continue;
      }
      if (next == null || key.compareTo(next) < 0) {
        next = key;
      }
    }
    return next;
  }

  String get coverageEnd => _data.coverageEnd;

  String get version => _data.version;
}
