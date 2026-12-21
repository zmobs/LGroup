import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';

/// 定时备份已触发时点的持久化缓存。
///
/// 这个文件在配置目录里，锁定状态下也能读写；它只记录「哪个时点已经处理过」，
/// 不保存密码或备份内容，损坏后重建最多导致补记几条跳过记录。
class AutoBackupStateStore {
  AutoBackupStateStore(this.directory);

  static const String fileName = 'auto_backup_state.json';
  static const int schemaVersion = 1;
  static const Duration retention = Duration(days: 14);

  final Directory directory;

  File get file => File(p.join(directory.path, fileName));

  Future<Set<String>> load() async {
    if (!await file.exists()) {
      return <String>{};
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      final raw = decoded is Map ? decoded['fired'] : decoded;
      if (raw is! List) {
        return <String>{};
      }
      return {
        for (final item in raw)
          if (item is String && DateTime.tryParse('$item:00') != null) item,
      };
    } catch (error) {
      AppLogger.instance.warn('AutoBackup', '读取定时备份状态失败，将按空缓存处理', error: error);
      return <String>{};
    }
  }

  Future<void> save(Set<String> fired) async {
    // 以集合里最新的时点为基准保留窗口，避免测试使用固定历史日期时被清掉。
    DateTime? latest;
    for (final key in fired) {
      final at = DateTime.tryParse('$key:00');
      if (at != null && (latest == null || at.isAfter(latest))) {
        latest = at;
      }
    }
    final cutoff = (latest ?? DateTime.now()).subtract(retention);
    final keys = fired.where((key) {
      final at = DateTime.tryParse('$key:00');
      return at != null && !at.isBefore(cutoff);
    }).toList()..sort();
    await writeStringAtomically(
      file,
      jsonEncode({'version': schemaVersion, 'fired': keys}),
    );
  }
}
