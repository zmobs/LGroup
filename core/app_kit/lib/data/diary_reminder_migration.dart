import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../models/diary_reminder.dart';
import 'diary_reminder_markdown.dart';
import 'diary_repository.dart';
import 'reminder_repository.dart';

/// 把旧版提醒（日记正文里的 `<!-- r:... -->` 行和 reminders.json）
/// 一次性导入数据库，并从日记正文中剥离。
///
/// 完成后写入 `app_meta` 标记，后续启动不再扫描。
class DiaryReminderMigration {
  DiaryReminderMigration({
    required this.directory,
    required this.diaryRepository,
    required this.repository,
  });

  static const String markerKey = 'reminder_migration_v1';
  static const String legacyFileName = 'reminders.json';

  final Directory directory;
  final DiaryRepository diaryRepository;
  final ReminderRepository repository;

  /// 返回是否实际执行了迁移。
  Future<bool> run() async {
    if (await repository.hasMarker(markerKey)) {
      return false;
    }

    await _importDiaryLines();
    await _importLegacyJson();
    await repository.setMarker(markerKey, DateTime.now().toIso8601String());
    return true;
  }

  Future<void> _importDiaryLines() async {
    final dates = await diaryRepository.entryDates();
    for (final dateKey in dates) {
      try {
        final content = await diaryRepository.contentFor(dateKey);
        final parsed = DiaryReminderMarkdown.parse(dateKey, content);
        if (parsed.reminders.isEmpty &&
            !content.contains(RegExp(r'<!--\s*r:'))) {
          continue;
        }
        await repository.insertAll(parsed.reminders);
        final stripped = DiaryReminderMarkdown.stripReminderLines(content);
        if (stripped != content) {
          await diaryRepository.save(dateKey, stripped);
        }
        for (final issue in parsed.issues) {
          AppLogger.instance.warn(
            'DiaryReminder',
            '迁移时跳过无法识别的提醒行：${issue.dateKey} 第 ${issue.lineNumber} 行',
          );
        }
      } catch (error, stackTrace) {
        AppLogger.instance.error(
          'DiaryReminder',
          '迁移日记提醒失败：$dateKey',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> _importLegacyJson() async {
    final file = File(p.join(directory.path, legacyFileName));
    if (!await file.exists()) {
      return;
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
      final rawList = decoded is Map ? decoded['reminders'] : decoded;
      final reminders = <DiaryReminder>[];
      if (rawList is List) {
        for (final raw in rawList) {
          final reminder = DiaryReminder.fromJson(raw);
          if (reminder != null) {
            reminders.add(reminder);
          }
        }
      }
      await repository.insertAll(reminders);
      // 保留备份方便人工找回；扫描只读取 reminders.json 本身。
      final backup = File('${file.path}.migrated');
      if (await backup.exists()) {
        await backup.delete();
      }
      await file.rename(backup.path);
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'DiaryReminder',
        '迁移 reminders.json 失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
