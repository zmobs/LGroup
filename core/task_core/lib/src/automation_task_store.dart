import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'automation_task.dart';

/// 存储层的告警出口（解析失败、读写异常）。
///
/// 纯 Dart 内核不依赖宿主日志系统，由调用方注入；不传时静默忽略。
typedef AutomationTaskStoreWarn = void Function(
  String message,
  Object? error,
  StackTrace? stackTrace,
);

/// 自动化任务定义的持久化存储。
///
/// 一个文件同时保存任务定义与调度状态（`lastRunAt` / `nextRunAt`），
/// 避免定义文件和运行状态文件分开后出现一半新一半旧。
///
/// 定义属于本机：不随账号同步、不进备份（见 `doc/builtin-module-sync-plan.md`）。
class AutomationTaskStore {
  AutomationTaskStore({required Directory rootDirectory, this.onWarn})
    : _directory = rootDirectory;

  static const String fileName = 'automation_tasks.json';
  static const int schemaVersion = 1;

  final Directory _directory;

  /// 解析 / 读写异常的告警回调，由宿主注入（例如应用日志）。
  final AutomationTaskStoreWarn? onWarn;

  Future<void> _writeQueue = Future<void>.value();

  File get file => File(p.join(_directory.path, fileName));

  /// 等待排队的写入完成。
  Future<void> get idle => _writeQueue;

  Future<List<AutomationTaskRecord>> load() async {
    try {
      if (!await file.exists()) {
        return <AutomationTaskRecord>[];
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return <AutomationTaskRecord>[];
      }
      final rawTasks = decoded['tasks'];
      if (rawTasks is! List) {
        return <AutomationTaskRecord>[];
      }
      final records = <AutomationTaskRecord>[];
      final seen = <String>{};
      for (final item in rawTasks) {
        if (item is! Map) {
          continue;
        }
        final AutomationTaskRecord record;
        try {
          record = AutomationTaskRecord.fromJson(
            Map<String, dynamic>.from(item),
          );
        } catch (error) {
          onWarn?.call('跳过无法解析的任务记录', error, null);
          continue;
        }
        // 没有脚本的任务无法执行，直接丢弃；重复 id 保留第一条。
        if (record.task.id.trim().isEmpty ||
            record.task.script.trim().isEmpty ||
            !seen.add(record.task.id)) {
          continue;
        }
        records.add(record);
      }
      return records;
    } catch (error, stackTrace) {
      onWarn?.call('读取自动化任务失败，按空列表处理', error, stackTrace);
      return <AutomationTaskRecord>[];
    }
  }

  Future<void> save(List<AutomationTaskRecord> records) {
    final payload = jsonEncode(<String, Object?>{
      'version': schemaVersion,
      'tasks': records.map((record) => record.toJson()).toList(),
    });
    final next = _writeQueue.then((_) => _writeStringAtomically(file, payload));
    // 单次保存失败不能卡死后续保存；调用方拿到的仍是失败 Future。
    _writeQueue = next.catchError((Object _) {});
    return next;
  }
}

int _tempCounter = 0;

Future<void> _writeStringAtomically(File file, String content) async {
  await file.parent.create(recursive: true);
  final temp = File(
    '${file.path}.${DateTime.now().microsecondsSinceEpoch}-${_tempCounter++}.tmp',
  );
  try {
    await temp.writeAsString(content, flush: true);
    await temp.rename(file.path);
  } catch (_) {
    try {
      if (await temp.exists()) {
        await temp.delete();
      }
    } catch (_) {}
    rethrow;
  }
}
