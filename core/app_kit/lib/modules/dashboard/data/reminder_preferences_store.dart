import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/app_logger.dart';
import '../domain/reminder_preferences.dart';

/// `reminder_preferences.json` 的读写封装。
///
/// 与规则文件一样走「临时文件 + rename」原子替换；文件损坏时回退到默认
/// 设置并写 ERROR 日志，不让提醒中心因为偏好文件起不来。
class ReminderPreferencesStore {
  ReminderPreferencesStore(this._dataDirectory);

  Directory _dataDirectory;

  File get file =>
      File(p.join(_dataDirectory.path, 'reminder_preferences.json'));

  Future<void> setDirectory(Directory directory) async {
    if (p.equals(
      p.normalize(directory.path),
      p.normalize(_dataDirectory.path),
    )) {
      return;
    }
    _dataDirectory = directory;
  }

  Future<ReminderPreferences> load() async {
    try {
      final content = await file.readAsString();
      if (content.trim().isEmpty) {
        return ReminderPreferences.defaults;
      }
      return ReminderPreferences.fromJson(jsonDecode(content));
    } on FileSystemException {
      return ReminderPreferences.defaults;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Reminder',
        '提醒偏好文件损坏，按默认设置处理：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return ReminderPreferences.defaults;
    }
  }

  Future<void> save(ReminderPreferences preferences) async {
    await _dataDirectory.create(recursive: true);
    final temporary = File('${file.path}.tmp');
    try {
      await temporary.writeAsString(
        jsonEncode(preferences.toJson()),
        flush: true,
      );
      if (await file.exists()) {
        await file.delete();
      }
      await temporary.rename(file.path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Reminder',
        '保存提醒偏好失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    } finally {
      if (await temporary.exists()) {
        try {
          await temporary.delete();
        } catch (_) {}
      }
    }
  }
}
