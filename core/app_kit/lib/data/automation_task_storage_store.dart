import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import 'app_config.dart';

/// 每个任务独立的 `app.storage` 持久化。
///
/// 文件写在配置根目录的 `automation_storage/<taskId>.json`，与任务定义分开；
/// 单个任务最多 200 个键、512 KiB，具体限制由 `TaskApiHost` 执行。
class AutomationTaskStorageStore {
  AutomationTaskStorageStore({Directory? rootDirectory, AppConfig? config})
    : directory = Directory(
        p.join(
          (rootDirectory ?? (config ?? AppConfig.instance).rootDirectory).path,
          'automation_storage',
        ),
      );

  static const int schemaVersion = 1;

  final Directory directory;
  Future<void> _writeQueue = Future<void>.value();

  Future<void> get idle => _writeQueue;

  File fileFor(String taskId) =>
      File(p.join(directory.path, '${_safeTaskId(taskId)}.json'));

  Future<Map<String, String>> load(String taskId) async {
    final file = fileFor(taskId);
    try {
      if (!await file.exists()) {
        return <String, String>{};
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return <String, String>{};
      }
      final raw = decoded['values'];
      if (raw is! Map) {
        return <String, String>{};
      }
      final values = <String, String>{};
      for (final entry in raw.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String) {
          values[key] = value;
        }
      }
      return values;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Automation',
        '读取任务存储失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return <String, String>{};
    }
  }

  Future<void> save(String taskId, Map<String, String> values) {
    final payload = jsonEncode(<String, Object?>{
      'version': schemaVersion,
      'values': values,
    });
    final next = _writeQueue.then(
      (_) => writeStringAtomically(fileFor(taskId), payload),
    );
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  /// 任务 id 只保留文件系统安全字符，避免 `../` 之类逃出目录。
  static String _safeTaskId(String taskId) {
    var normalized = taskId.trim().replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    // 去掉开头的点和连续点，避免生成 `..`、隐藏文件之类的名字。
    normalized = normalized
        .replaceAll(RegExp(r'^\.+'), '')
        .replaceAll(RegExp(r'\.{2,}'), '_');
    final fallback = normalized.isEmpty ? 'task' : normalized;
    return fallback.length <= 100 ? fallback : fallback.substring(0, 100);
  }
}
