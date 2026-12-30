import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';

/// 记录已经触发过的提醒指纹，用于防止重复通知。
///
/// 这个文件不是提醒的事实来源：提醒本身保存在日记正文里，这里只保存
/// 「通知已经发出、但正文可能还没来得及勾选」的指纹，因此可以随时删除重建。
class DiaryReminderStateStore {
  DiaryReminderStateStore(this.directory);

  static const String fileName = 'reminder_state.json';
  static const int schemaVersion = 1;

  final Directory directory;

  File get file => File(p.join(directory.path, fileName));

  Future<Set<String>> load() async {
    if (!await file.exists()) {
      return <String>{};
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      final rawList = decoded is Map ? decoded['fired'] : decoded;
      if (rawList is! List) {
        return <String>{};
      }
      return {
        for (final raw in rawList)
          if (raw is String && raw.trim().isNotEmpty) raw,
      };
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'DiaryReminderStateStore',
        '读取提醒状态缓存失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      // 缓存损坏时按空集合处理，正文中的 [x] 仍然能防止重复提醒。
      return <String>{};
    }
  }

  Future<void> save(Set<String> fired) async {
    await directory.create(recursive: true);
    final payload = jsonEncode({
      'version': schemaVersion,
      'fired': fired.toList()..sort(),
    });
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(payload, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await temporary.rename(file.path);
  }
}
