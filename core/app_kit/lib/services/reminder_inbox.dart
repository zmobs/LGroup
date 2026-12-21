import 'dart:async';
import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart' as core;

import '../core/app_logger.dart';
import '../modules/dashboard/application/reminder_service.dart';

/// 构建守望等外部进程投递提醒的入口：`<数据目录>/reminder_inbox/*.json`。
///
/// 解析与落库都交给提醒中心内核（[core.ReminderCenter.importInbox]），这里只
/// 负责"定期扫 + 导入后刷新界面"，不再自己解析 JSON 或直接写 SQLite。
///
/// 为什么保留文件收件箱：构建结束的时候应用可能没开，文件能等到下次启动再
/// 导入；外部进程也不必依赖 CLI 二进制是否存在。新的应用接入优先用
/// `remind add`（见 packages/reminder_core），文件格式作为兼容入口保留。
class ReminderInbox {
  ReminderInbox({
    required this.directory,
    required this.reminders,
    required this.center,
    this.scanInterval = const Duration(seconds: 15),
  });

  final Directory directory;
  final ReminderService reminders;
  final core.ReminderCenter center;
  final Duration scanInterval;

  Timer? _timer;
  bool _scanning = false;
  bool _disposed = false;

  /// 内核存储文件上次看到的修改时间，用来发现 CLI / 外部应用的直接写入。
  DateTime? _lastStoreStamp;

  /// 立刻扫一遍，之后按 [scanInterval] 周期性扫描。
  void start() {
    if (_timer != null) {
      return;
    }
    unawaited(importPending());
    _timer = Timer.periodic(scanInterval, (_) => unawaited(importPending()));
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }

  /// 导入当前积压的文件，返回新导入的提醒条数。
  Future<int> importPending() async {
    if (_disposed || _scanning) {
      return 0;
    }
    _scanning = true;
    try {
      final result = await center.importInbox(directory);
      if (result.imported > 0) {
        // refresh 会重新读内核存储并通知界面：提醒中心立刻能看到新条目。
        await reminders.refresh();
        AppLogger.instance.info(
          'ReminderInbox',
          '导入 ${result.imported} 条外部提醒（跳过 ${result.skipped}，'
              '坏文件 ${result.quarantined}）',
        );
      }
      await _refreshIfStoreChanged();
      return result.imported;
    } on Object catch (error, stackTrace) {
      AppLogger.instance.error(
        'ReminderInbox',
        '扫描外部提醒目录失败',
        error: error,
        stackTrace: stackTrace,
      );
      return 0;
    } finally {
      _scanning = false;
    }
  }

  /// 外部应用可能直接调 `remind` 写内核存储（不经过收件箱）。
  ///
  /// 这里按存储文件的修改时间判断有没有变化，变了就 refresh，界面才能在
  /// 十几秒内看到 CLI 新写入的通知/提醒，而不是等下次重启。
  Future<void> _refreshIfStoreChanged() async {
    final file = center.store.file;
    try {
      if (!await file.exists()) {
        return;
      }
      final stat = await file.stat();
      final stamp = stat.modified;
      if (_lastStoreStamp != null && !stamp.isAfter(_lastStoreStamp!)) {
        return;
      }
      _lastStoreStamp = stamp;
      await reminders.refresh();
    } on FileSystemException {
      // 读不到时间戳就等下一轮；不影响收件箱导入。
    }
  }
}
