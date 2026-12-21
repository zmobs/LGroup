import '../models/diary_reminder.dart';

/// 提醒的持久化接口。
///
/// 服务层只依赖这组方法：默认实现是 SQLite（`DiaryReminderRepository`），
/// 主力端改用提醒中心内核的文件存储（`CoreReminderRepository`）。
/// 这样同一个服务既能跑既有测试，也能把 UI 变成 CLI 内核的客户端。
abstract class ReminderRepository {
  Future<List<DiaryReminder>> loadAll();

  Future<void> insert(DiaryReminder reminder);

  /// 批量导入；编号已存在时保留已有记录（迁移旧提醒时用）。
  Future<void> insertAll(Iterable<DiaryReminder> reminders);

  Future<void> update(DiaryReminder reminder);

  Future<void> delete(String id);

  /// 按状态汇总数量，键为 [DiaryReminder.statusPending] / [DiaryReminder.statusDone]。
  Future<Map<String, int>> statusCounts();

  /// 按编号批量取提醒文案，供标签搜索展示提醒标题。
  Future<Map<String, String>> messagesByIds(Iterable<String> ids);

  /// 迁移标记（一次性导入只跑一次）。
  Future<bool> hasMarker(String key);

  Future<void> setMarker(String key, String value);
}
