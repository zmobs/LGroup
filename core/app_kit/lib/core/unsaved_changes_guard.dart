import 'dart:async';

import 'app_logger.dart';

/// 跨页面收集「退出/重建前必须先保存」的编辑器。
///
/// 数据目录切换和备份恢复会整体重建界面、替换文件，如果某个编辑器还有未保存
/// 内容，直接 dispose 会静默丢数据。各编辑器在挂载时登记一个保存回调，组合根
/// 在这些高风险操作前统一 flush；任一保存失败就中止操作。
class UnsavedChangesGuard {
  UnsavedChangesGuard._();

  static final Set<Future<bool> Function()> _flushers = {};

  /// 登记保存回调，返回注销函数。
  static void Function() register(Future<bool> Function() flush) {
    _flushers.add(flush);
    return () => _flushers.remove(flush);
  }

  /// 依次保存所有登记过的编辑器；返回 false 表示有内容未能保存。
  static Future<bool> flushAll() async {
    for (final flush in _flushers.toList()) {
      try {
        if (!await flush()) {
          return false;
        }
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'UnsavedChangesGuard',
          '保存未保存内容失败，中止操作',
          error: error,
          stackTrace: stackTrace,
        );
        return false;
      }
    }
    return true;
  }
}
