import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart' as core;
import 'package:path/path.dart' as p;

import 'attention_rule.dart';

/// 条件提醒规则定义的存储：落在提醒内核的 `reminders.json`，随账号同步。
///
/// 运行态（phase / 最近触发 / 待确认事件）仍由 `AttentionRuleStore` 持有，
/// 两者按规则 id 关联；这里只做定义与提醒条目之间的映射。
class ReminderRuleRepository {
  ReminderRuleRepository(this._center);

  core.ReminderCenter _center;

  core.ReminderCenter get center => _center;

  /// 切号 / 切数据目录后指向新的账号级提醒文件。
  Future<void> setDirectory(Directory root) async {
    final file = core.ReminderStore.defaultFile(root.path);
    if (p.equals(
      p.normalize(_center.store.file.path),
      p.normalize(file.path),
    )) {
      return;
    }
    _center = core.ReminderCenter(store: core.ReminderStore(file));
  }

  /// 读取全部条件提醒定义；不是 condition 的条目直接跳过。
  Future<List<AttentionRule>> load() async {
    final reminders = await _center.list(kind: core.ReminderKind.condition);
    final rules = <AttentionRule>[];
    for (final reminder in reminders) {
      final rule = AttentionRule.fromReminder(reminder);
      if (rule != null) {
        rules.add(rule);
      }
    }
    return rules;
  }

  /// 新建或整条覆盖；同 id 保留旧 `createdAt`。
  Future<void> upsert(AttentionRule rule) {
    return _center.put(rule.toReminder(createdAt: DateTime.now()));
  }

  /// 删除定义；运行态由调用方清理。
  Future<void> remove(String id) => _center.cancel(id).then((_) {});
}
