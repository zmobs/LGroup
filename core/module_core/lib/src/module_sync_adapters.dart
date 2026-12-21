import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart'
    show Reminder, ReminderStore;
import 'package:path/path.dart' as p;

import 'attention_rule.dart';
import 'attention_rule_store.dart';
import 'dashboard_panel_store.dart';
import 'module_sync_engine.dart';

/// 同步把远端合并结果落盘后的回调（参数是本次落盘的本地根目录）。
typedef ModuleSyncApplied = Future<void> Function(Directory root);

/// 提醒模块的本地读写适配器：`<root>/reminders/reminders.json`。
///
/// 主终端（Flutter）与 worker（daemon / CLI）共用同一份读写与排序口径。
ModuleSyncAdapter remindersSyncAdapter({
  String module = 'reminders',
  ModuleSyncApplied? onApplied,
}) {
  ReminderStore store(Directory root) =>
      ReminderStore(File(p.join(root.path, 'reminders', 'reminders.json')));
  return ModuleSyncAdapter(
    module: module,
    load: (root) async {
      final result = <String, Map<String, Object?>>{};
      for (final reminder in await store(root).load()) {
        result[reminder.id] = reminder.toJson();
      }
      return result;
    },
    apply: (root, records) async {
      final parsed = <Reminder>[];
      for (final data in records.values) {
        final reminder = Reminder.fromJson(data);
        if (reminder != null) {
          parsed.add(reminder);
        }
      }
      parsed.sort((a, b) {
        final byTime = a.scheduledAt.compareTo(b.scheduledAt);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
      await store(root).mutate((items) {
        items
          ..clear()
          ..addAll(parsed);
      });
      await onApplied?.call(root);
    },
  );
}

/// 条件规则模块的本地读写适配器：`<root>/dashboard_rules.json`。
///
/// 规则定义按同步结果整体替换；规则的运行状态与待确认事件只保留仍存在的规则，
/// 不改写其内容（它们只在本机评估，不参与账号同步）。
ModuleSyncAdapter attentionRulesSyncAdapter({
  String module = 'attention_rules',
  AttentionRuleStoreErrorHandler? onError,
  ModuleSyncApplied? onApplied,
}) {
  return ModuleSyncAdapter(
    module: module,
    load: (root) async {
      final result = <String, Map<String, Object?>>{};
      final document = await AttentionRuleStore(root, onError: onError).load();
      for (final rule in document.rules) {
        result[rule.id] = rule.toJson();
      }
      return result;
    },
    apply: (root, records) async {
      final store = AttentionRuleStore(root, onError: onError);
      final document = await store.load();
      final merged = <AttentionRule>[];
      final seen = <String>{};
      for (final existing in document.rules) {
        final data = records[existing.id];
        if (data == null) {
          continue;
        }
        final rule = AttentionRule.fromJson(data);
        if (rule != null) {
          merged.add(rule);
          seen.add(existing.id);
        }
      }
      final newIds =
          records.keys.where((id) => !seen.contains(id)).toList(growable: false)
            ..sort();
      for (final id in newIds) {
        final rule = AttentionRule.fromJson(records[id]);
        if (rule != null) {
          merged.add(rule);
        }
      }
      final nextDocument = AttentionRuleDocument(
        version: document.version,
        rules: merged,
        states: {
          for (final entry in document.states.entries)
            if (records.containsKey(entry.key)) entry.key: entry.value,
        },
        pendingEvents: [
          for (final event in document.pendingEvents)
            if (records.containsKey(event.rule.id)) event,
        ],
      );
      await store.save(nextDocument);
      await onApplied?.call(root);
    },
  );
}

/// 数据大盘面板配置的本地读写适配器：`<root>/dashboard_panels.json`。
///
/// 顶部面板选择与顺序是一份整体偏好，固定为一条记录 `home_panels`
/// （payload `{homePanelIds: [...]}`）：整份按 LWW 覆盖，取消选择全部时是
/// 空列表而不是删除记录，避免与「从未配置」的默认展示混淆。LWW 期间两台
/// 设备各自改过选择，以后写入者为整份结果。
///
/// [maxPanels] 只限制同步落盘时的顶部槽位数量上限（与主终端
/// `DashboardService.maxWidgets` 对齐），不裁剪具体面板是否存在——本机没装
/// 的面板 id 保留，避免把别的设备的面板选择删掉。
ModuleSyncAdapter dashboardPanelsSyncAdapter({
  String module = 'dashboard_panels',
  int maxPanels = 4,
  DashboardPanelStoreErrorHandler? onError,
  ModuleSyncApplied? onApplied,
}) {
  const String recordId = 'home_panels';
  return ModuleSyncAdapter(
    module: module,
    load: (root) async {
      final prefs = await DashboardPanelStore(root, onError: onError).load();
      if (prefs == null) {
        return const <String, Map<String, Object?>>{};
      }
      return <String, Map<String, Object?>>{
        recordId: <String, Object?>{'homePanelIds': prefs.homePanelIds},
      };
    },
    apply: (root, records) async {
      final store = DashboardPanelStore(root, onError: onError);
      final record = records[recordId];
      if (record == null) {
        await store.clear();
      } else {
        final raw = record['homePanelIds'];
        final ids = <String>[];
        if (raw is List) {
          for (final item in raw) {
            if (item is! String) {
              continue;
            }
            final id = item.trim();
            if (id.isNotEmpty && !ids.contains(id)) {
              ids.add(id);
              if (ids.length >= maxPanels) {
                break;
              }
            }
          }
        }
        await store.save(DashboardPanelPrefs(homePanelIds: ids));
      }
      await onApplied?.call(root);
    },
  );
}
