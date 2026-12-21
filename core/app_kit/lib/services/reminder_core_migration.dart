import 'dart:io';

import 'package:dobuilder_reminder_core/dobuilder_reminder_core.dart' as core;
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../data/core_reminder_repository.dart';
import '../data/diary_meta_database.dart';
import '../data/diary_reminder_repository.dart';

/// 把提醒从 SQLite（`diary_annotations.db` 的 reminders 表）一次性搬到
/// 提醒中心内核的 JSON 存储，让 CLI 与界面共用同一份事实来源。
///
/// 只在首次执行：成功后写 `.migrated-from-sqlite` 标记；内核里已有数据
/// （例如先用过 `remind` CLI）时直接打标记、不回灌旧行，避免复活已删除的提醒。
///
/// 返回 false 表示迁移失败，调用方应继续用 SQLite 存储（宁可旧路径，也不丢数据）。
Future<bool> migrateRemindersToCore({
  required Directory diaryDirectory,
  required core.ReminderCenter center,
}) async {
  // 标记跟提醒存储同目录：未登录就是旧的 `<data>/reminders/.migrated-from-sqlite`，
  // 登录后落在账号目录里，各账号独立判断是否迁移过。
  final marker = File(
    p.join(center.store.file.parent.path, '.migrated-from-sqlite'),
  );
  try {
    if (await marker.exists()) {
      return true;
    }
    final existing = await center.list();
    if (existing.isNotEmpty) {
      await _writeMarker(marker);
      return true;
    }

    final database = DiaryMetaDatabase(diaryDirectory);
    try {
      final repository = DiaryReminderRepository(database);
      final rows = await repository.loadAll();
      for (final row in rows) {
        await center.put(CoreReminderRepository.toCore(row));
      }
      await _writeMarker(marker);
      if (rows.isNotEmpty) {
        AppLogger.instance.info('Reminder', '已把 ${rows.length} 条提醒迁移到提醒中心内核');
      }
      return true;
    } finally {
      await database.close();
    }
  } on Object catch (error, stackTrace) {
    AppLogger.instance.error(
      'Reminder',
      '提醒迁移到内核失败，这次继续用 SQLite 存储',
      error: error,
      stackTrace: stackTrace,
    );
    return false;
  }
}

Future<void> _writeMarker(File marker) async {
  await marker.parent.create(recursive: true);
  await marker.writeAsString(DateTime.now().toIso8601String(), flush: true);
}

/// 未登录期间的提醒文件：沿用旧的 `<data>/reminders/reminders.json`。
File _localReminderFile(Directory dataDirectory) =>
    File(p.join(dataDirectory.path, 'reminders', 'reminders.json'));

/// 指定账号的提醒文件：`<data>/modules/<accountId>/reminders/reminders.json`。
File _accountReminderFile(Directory dataDirectory, String accountId) {
  final root = core.moduleDataRoot(dataDirectory, accountId: accountId);
  return File(p.join(root.path, 'reminders', 'reminders.json'));
}

File _mergeMarker(Directory dataDirectory, String accountId) {
  final root = core.moduleDataRoot(dataDirectory, accountId: accountId);
  return File(p.join(root.path, 'reminders', '.local-merge-decided'));
}

/// 未登录期间本机提醒条数；供首次登录时决定是否提示「并入账号」。
Future<int> localReminderCount(Directory dataDirectory) async {
  try {
    final file = _localReminderFile(dataDirectory);
    if (!await file.exists()) {
      return 0;
    }
    return (await core.ReminderStore(file).load()).length;
  } on Object {
    return 0;
  }
}

/// 这个账号是否已经问过「是否并入本机提醒」，同一账号只问一次。
Future<bool> localMergeDecided(
  Directory dataDirectory,
  String accountId,
) async {
  try {
    return await _mergeMarker(dataDirectory, accountId).exists();
  } on Object {
    return false;
  }
}

Future<void> markLocalMergeDecided(
  Directory dataDirectory,
  String accountId,
) async {
  try {
    final marker = _mergeMarker(dataDirectory, accountId);
    await marker.parent.create(recursive: true);
    await marker.writeAsString(DateTime.now().toIso8601String(), flush: true);
  } on Object {
    // 标记写不进去最多下次再问一次，不影响数据。
  }
}

/// 首次登录把本机提醒并入账号目录：按 id 合并，账号里已有的不覆盖。
///
/// 旧提醒没有 `runOn` 时绑定到当前设备——并入账号后会出现在其他设备上，
/// 不绑定的话每台设备都会重复弹。返回实际并入的条数。
Future<int> mergeLocalRemindersIntoAccount({
  required Directory dataDirectory,
  required String accountId,
  String? deviceId,
}) async {
  final localFile = _localReminderFile(dataDirectory);
  final targetFile = _accountReminderFile(dataDirectory, accountId);
  if (p.equals(p.normalize(localFile.path), p.normalize(targetFile.path))) {
    return 0;
  }
  try {
    if (!await localFile.exists()) {
      return 0;
    }
    final local = await core.ReminderStore(localFile).load();
    if (local.isEmpty) {
      return 0;
    }
    final localDevice = deviceId?.trim() ?? '';
    final target = core.ReminderStore(targetFile);
    var merged = 0;
    await target.mutate((items) {
      final ids = {for (final item in items) item.id};
      for (final item in local) {
        if (ids.contains(item.id)) {
          continue;
        }
        items.add(
          localDevice.isNotEmpty && item.runOn == null
              ? item.copyWith(runOn: core.RunOn.one(localDevice))
              : item,
        );
        merged++;
      }
    });
    return merged;
  } on Object catch (error, stackTrace) {
    AppLogger.instance.error(
      'Reminder',
      '把本机提醒并入账号失败',
      error: error,
      stackTrace: stackTrace,
    );
    return 0;
  }
}
