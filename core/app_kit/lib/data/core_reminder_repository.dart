import 'dart:convert';
import 'dart:io';

import 'package:lgroup_reminder_core/lgroup_reminder_core.dart' as core;

import '../models/diary_reminder.dart';
import 'reminder_repository.dart';

/// [ReminderRepository] 的提醒中心内核实现：数据落在
/// `<数据目录>/reminders/reminders.json`，与 `remind` CLI 共用同一份。
///
/// 映射规则（UI 模型 ↔ 内核模型）：
/// - `message` ↔ `title`，`body/url/source/severity` 原样带过；
/// - `status` ↔ `pending/done`，`notifiedAt` ↔ `announcedAt`；
/// - `kind` 为 `timer` 时参与到点调度，`notice` 只作为待确认通知。
class CoreReminderRepository implements ReminderRepository {
  CoreReminderRepository(this.center);

  final core.ReminderCenter center;

  File get _markersFile => File('${center.store.file.path}.markers.json');

  @override
  Future<List<DiaryReminder>> loadAll() async {
    final reminders = await center.list();
    return [for (final reminder in reminders) toDiary(reminder)];
  }

  @override
  Future<void> insert(DiaryReminder reminder) => center.put(toCore(reminder));

  @override
  Future<void> insertAll(Iterable<DiaryReminder> reminders) async {
    for (final reminder in reminders) {
      await center.put(toCore(reminder));
    }
  }

  @override
  Future<void> update(DiaryReminder reminder) => center.put(toCore(reminder));

  @override
  Future<void> delete(String id) => center.cancel(id).then((_) {});

  @override
  Future<Map<String, int>> statusCounts() async {
    final counts = <String, int>{};
    for (final reminder in await center.list()) {
      if (reminder.kind == core.ReminderKind.condition) {
        continue;
      }
      final key = reminder.isDone
          ? DiaryReminder.statusDone
          : DiaryReminder.statusPending;
      counts[key] = (counts[key] ?? 0) + 1;
    }
    return counts;
  }

  @override
  Future<Map<String, String>> messagesByIds(Iterable<String> ids) async {
    final targets = ids.toSet();
    if (targets.isEmpty) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    for (final reminder in await center.list()) {
      if (targets.contains(reminder.id)) {
        result[reminder.id] = reminder.title;
      }
    }
    return result;
  }

  @override
  Future<bool> hasMarker(String key) async {
    final markers = await _readMarkers();
    return markers.containsKey(key);
  }

  @override
  Future<void> setMarker(String key, String value) async {
    final markers = await _readMarkers();
    markers[key] = value;
    try {
      await _markersFile.parent.create(recursive: true);
      final temp = File('${_markersFile.path}.$pid.tmp');
      await temp.writeAsString(jsonEncode(markers), flush: true);
      await temp.rename(_markersFile.path);
    } on FileSystemException {
      // 标记写不进去只会让一次性迁移下次重跑；迁移本身按 id 幂等，不致命。
    }
  }

  Future<Map<String, Object?>> _readMarkers() async {
    try {
      if (!await _markersFile.exists()) {
        return <String, Object?>{};
      }
      final decoded = jsonDecode(await _markersFile.readAsString());
      if (decoded is Map) {
        return <String, Object?>{
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        };
      }
    } on FormatException {
      // 坏了当作没有标记。
    } on FileSystemException {
      // 同上。
    }
    return <String, Object?>{};
  }

  static core.Reminder toCore(DiaryReminder reminder) {
    return core.Reminder(
      id: reminder.id,
      title: reminder.message,
      body: reminder.body,
      url: reminder.url,
      pageId: reminder.pageId,
      kind: reminder.kind,
      source: reminder.source,
      sender: reminder.sender,
      severity: reminder.severity,
      scheduledAt: reminder.scheduledAt,
      createdAt: reminder.createdAt ?? reminder.scheduledAt,
      remindDaily: reminder.remindDaily,
      runOn: reminder.runOn,
      delivery: reminder.delivery,
      condition: reminder.condition,
      announcedAt: reminder.notifiedAt,
      completedAt: reminder.completedAt,
      status: reminder.isDone
          ? core.ReminderStatus.done
          : core.ReminderStatus.pending,
    );
  }

  static DiaryReminder toDiary(core.Reminder reminder) {
    return DiaryReminder(
      id: reminder.id,
      scheduledAt: reminder.scheduledAt,
      message: reminder.title,
      status: reminder.isDone
          ? DiaryReminder.statusDone
          : DiaryReminder.statusPending,
      remindDaily: reminder.remindDaily,
      createdAt: reminder.createdAt,
      completedAt: reminder.completedAt,
      notifiedAt: reminder.announcedAt,
      kind: reminder.kind,
      source: reminder.source,
      sender: reminder.sender,
      body: reminder.body,
      url: reminder.url,
      pageId: reminder.pageId,
      severity: reminder.severity,
      runOn: reminder.runOn,
      delivery: reminder.delivery,
      condition: reminder.condition,
    );
  }
}
