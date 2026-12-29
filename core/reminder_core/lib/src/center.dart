import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'legacy_inbox.dart';
import 'reminder.dart';
import 'run_on.dart';
import 'sender.dart';
import 'store.dart';

/// 参数/校验错误。CLI 映射成退出码 2。
class ReminderValidationException implements Exception {
  const ReminderValidationException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 找不到提醒。CLI 映射成退出码 4。
class ReminderNotFoundException implements Exception {
  const ReminderNotFoundException(this.id);

  final String id;

  @override
  String toString() => '找不到提醒：$id';
}

/// 一次旧格式收件箱导入的结果。
class InboxImportResult {
  const InboxImportResult({
    required this.imported,
    required this.skipped,
    required this.quarantined,
  });

  /// 新落库的条数。
  final int imported;

  /// 已存在（同 id）而跳过的条数。
  final int skipped;

  /// 格式不对、被改名 `.bad` 的条数。
  final int quarantined;
}

/// 提醒中心用例层：增删查、确认、导入。CLI 与 Flutter 共用同一份规则。
class ReminderCenter {
  ReminderCenter({
    required this.store,
    DateTime Function()? clock,
    String Function()? idGenerator,
  }) : _clock = clock ?? DateTime.now,
       _idGenerator = idGenerator ?? _defaultId;

  final ReminderStore store;
  final DateTime Function() _clock;
  final String Function() _idGenerator;

  /// 新增一条提醒；[id] 相同时幂等返回已有那条（不覆盖内容）。
  ///
  /// 定时提醒必须给 [scheduledAt]；通知类省略时按"现在"记。
  Future<Reminder> add({
    required String title,
    String body = '',
    String? url,
    ReminderKind kind = ReminderKind.notice,
    ReminderSeverity severity = ReminderSeverity.info,
    String source = 'manual',
    ReminderSender? sender,
    DateTime? scheduledAt,
    String? id,
    bool remindDaily = false,
    RunOn? runOn,
    ReminderDelivery? delivery,
    ReminderCondition? condition,
  }) {
    final now = _clock();
    final normalizedTitle = title.trim();
    if (normalizedTitle.isEmpty) {
      throw const ReminderValidationException('提醒标题不能为空');
    }
    if (normalizedTitle.length > ReminderLimits.titleMaxLength) {
      throw const ReminderValidationException(
        '标题最多 ${ReminderLimits.titleMaxLength} 个字',
      );
    }
    final normalizedBody = body.trim();
    if (normalizedBody.length > ReminderLimits.bodyMaxLength) {
      throw const ReminderValidationException(
        '正文最多 ${ReminderLimits.bodyMaxLength} 个字',
      );
    }
    final normalizedSource = source.trim().isEmpty ? 'manual' : source.trim();
    if (normalizedSource.length > ReminderLimits.sourceMaxLength) {
      throw const ReminderValidationException(
        '来源标识最多 ${ReminderLimits.sourceMaxLength} 个字',
      );
    }
    final normalizedUrl = url?.trim();
    if (normalizedUrl != null && normalizedUrl.isNotEmpty) {
      final parsed = Uri.tryParse(normalizedUrl);
      if (parsed == null ||
          !(parsed.isScheme('http') || parsed.isScheme('https'))) {
        throw const ReminderValidationException('链接必须是 http(s) 地址');
      }
    }
    final normalizedId = (id ?? '').trim();
    if (normalizedId.length > ReminderLimits.idMaxLength) {
      throw const ReminderValidationException(
        '提醒 id 最多 ${ReminderLimits.idMaxLength} 个字符',
      );
    }
    if (kind == ReminderKind.timer && scheduledAt == null) {
      throw const ReminderValidationException('定时提醒需要 scheduledAt');
    }
    if (kind == ReminderKind.condition && condition == null) {
      throw const ReminderValidationException('条件提醒需要 condition');
    }
    if (sender != null &&
        (sender.id.trim().isEmpty ||
            sender.name.trim().isEmpty ||
            sender.id.length > ReminderLimits.senderIdMaxLength ||
            sender.name.length > ReminderLimits.senderNameMaxLength)) {
      throw const ReminderValidationException('发信人信息不合法');
    }

    final reminder = Reminder(
      id: normalizedId.isEmpty ? _idGenerator() : normalizedId,
      title: normalizedTitle,
      body: normalizedBody,
      url: (normalizedUrl == null || normalizedUrl.isEmpty)
          ? null
          : normalizedUrl,
      kind: kind,
      source: normalizedSource,
      sender: sender ?? ReminderSender.forSource(normalizedSource),
      severity: severity,
      scheduledAt: (scheduledAt ?? now).toLocal(),
      createdAt: now,
      remindDaily: remindDaily,
      runOn: runOn,
      delivery: delivery,
      condition: condition,
    );

    return store.mutate((items) {
      for (final item in items) {
        if (item.id == reminder.id) {
          return item;
        }
      }
      items.add(reminder);
      return reminder;
    });
  }

  /// 覆盖写入：编辑提醒、从既有 SQLite 迁移时用。
  ///
  /// 同 id 整条替换（保留旧 `createdAt`），没有则新增；仍做与 [add] 相同的校验。
  Future<Reminder> put(Reminder reminder) {
    final normalized = reminder.sender == null
        ? reminder.copyWith(sender: ReminderSender.forSource(reminder.source))
        : reminder;
    return store.mutate((items) {
      Reminder? existing;
      for (final item in items) {
        if (item.id == normalized.id) {
          existing = item;
          break;
        }
      }
      _validate(normalized, existing: existing);
      for (var index = 0; index < items.length; index++) {
        if (items[index].id != normalized.id) {
          continue;
        }
        final merged = normalized.copyWith(createdAt: items[index].createdAt);
        items[index] = merged;
        return merged;
      }
      items.add(normalized);
      return normalized;
    });
  }

  void _validate(Reminder reminder, {Reminder? existing}) {
    if (reminder.title.trim().isEmpty) {
      throw const ReminderValidationException('标题不能为空');
    }
    // 上限收紧后，老数据里超长的标题 / 正文允许原样保留，避免升级后编辑被拒。
    final keptLegacyTitle =
        existing != null &&
        reminder.title.length > ReminderLimits.titleMaxLength &&
        reminder.title == existing.title;
    if (!keptLegacyTitle &&
        reminder.title.length > ReminderLimits.titleMaxLength) {
      throw const ReminderValidationException(
        '标题最多 ${ReminderLimits.titleMaxLength} 个字',
      );
    }
    final keptLegacyBody =
        existing != null &&
        reminder.body.length > ReminderLimits.bodyMaxLength &&
        reminder.body == existing.body;
    if (!keptLegacyBody &&
        reminder.body.length > ReminderLimits.bodyMaxLength) {
      throw const ReminderValidationException(
        '正文最多 ${ReminderLimits.bodyMaxLength} 个字',
      );
    }
    if (reminder.source.isEmpty ||
        reminder.source.length > ReminderLimits.sourceMaxLength) {
      throw const ReminderValidationException('来源标识不合法');
    }
    final sender = reminder.sender;
    if (sender != null) {
      if (sender.id.trim().isEmpty ||
          sender.name.trim().isEmpty ||
          sender.id.length > ReminderLimits.senderIdMaxLength ||
          sender.name.length > ReminderLimits.senderNameMaxLength) {
        throw const ReminderValidationException('发信人信息不合法');
      }
    }
    if (reminder.id.length > ReminderLimits.idMaxLength) {
      throw const ReminderValidationException(
        'id 最多 ${ReminderLimits.idMaxLength} 个字符',
      );
    }
    if (reminder.kind == ReminderKind.condition && reminder.condition == null) {
      throw const ReminderValidationException('条件提醒需要 condition');
    }
    final url = reminder.url;
    if (url != null && url.isNotEmpty) {
      final parsed = Uri.tryParse(url);
      if (parsed == null ||
          !(parsed.isScheme('http') || parsed.isScheme('https'))) {
        throw const ReminderValidationException('链接必须是 http(s) 地址');
      }
    }
  }

  /// 列出提醒；不传 [status] 时返回全部，按创建时间从新到旧。
  Future<List<Reminder>> list({
    ReminderStatus? status,
    String? source,
    String? senderId,
    ReminderKind? kind,
    int? limit,
  }) async {
    final senderFilter = senderId?.trim();
    final items =
        (await store.load())
            .where(
              (item) =>
                  (status == null || item.status == status) &&
                  (source == null || item.source == source) &&
                  (senderFilter == null ||
                      senderFilter.isEmpty ||
                      (item.sender ?? ReminderSender.forSource(item.source))
                              ?.id ==
                          senderFilter) &&
                  (kind == null || item.kind == kind),
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (limit != null && limit >= 0 && items.length > limit) {
      return items.sublist(0, limit);
    }
    return items;
  }

  Future<Reminder?> get(String id) async {
    for (final item in await store.load()) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }

  /// 确认（完成）一条提醒。幂等：已完成的直接返回。
  Future<Reminder> ack(String id) {
    final now = _clock();
    return store.mutate((items) {
      for (var index = 0; index < items.length; index++) {
        final item = items[index];
        if (item.id != id) {
          continue;
        }
        if (item.isDone) {
          return item;
        }
        final updated = item.copyWith(
          status: ReminderStatus.done,
          completedAt: now,
        );
        items[index] = updated;
        return updated;
      }
      throw ReminderNotFoundException(id);
    });
  }

  /// 删除一条提醒；不存在返回 false。
  Future<bool> cancel(String id) {
    return store.mutate((items) {
      final before = items.length;
      items.removeWhere((item) => item.id == id);
      return items.length != before;
    });
  }

  /// 标记"客户端已展示过"，只写 `announcedAt`，不改变待处理状态。
  Future<int> markAnnounced(Iterable<String> ids) {
    final targets = ids.toSet();
    if (targets.isEmpty) {
      return Future<int>.value(0);
    }
    final now = _clock();
    return store.mutate((items) {
      var changed = 0;
      for (var index = 0; index < items.length; index++) {
        final item = items[index];
        if (!targets.contains(item.id) || item.announcedAt != null) {
          continue;
        }
        items[index] = item.copyWith(announcedAt: now);
        changed += 1;
      }
      return changed;
    });
  }

  /// 导入旧格式收件箱目录（`*.json`）：成功即删文件，坏的改名 `.bad`。
  Future<InboxImportResult> importInbox(
    Directory directory, {
    String defaultSource = 'inbox',
  }) async {
    if (!await directory.exists()) {
      return const InboxImportResult(imported: 0, skipped: 0, quarantined: 0);
    }
    final files = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.json')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));

    var imported = 0;
    var skipped = 0;
    var quarantined = 0;
    for (final file in files) {
      LegacyInboxEntry entry;
      try {
        final decoded = jsonDecode(await file.readAsString());
        entry = parseLegacyInbox(
          decoded,
          fallbackId: p.basenameWithoutExtension(file.path),
          now: _clock(),
        );
      } on FormatException {
        await _quarantine(file);
        quarantined += 1;
        continue;
      }
      final existing = await get(entry.id);
      if (existing != null) {
        await _deleteQuietly(file);
        skipped += 1;
        continue;
      }
      await add(
        id: entry.id,
        title: entry.title,
        body: entry.body,
        url: entry.url,
        kind: ReminderKind.notice,
        severity: entry.severity,
        source: entry.source.isEmpty ? defaultSource : entry.source,
        scheduledAt: entry.scheduledAt,
      );
      await _deleteQuietly(file);
      imported += 1;
    }
    return InboxImportResult(
      imported: imported,
      skipped: skipped,
      quarantined: quarantined,
    );
  }

  Future<void> _quarantine(File file) async {
    try {
      final stamp = _clock().millisecondsSinceEpoch;
      await file.rename('${file.path}.$stamp.bad');
    } on FileSystemException {
      // 改不了名就留着，下次扫描会再试；不影响其他条目导入。
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // 删不掉时下次导入会因 id 已存在而跳过，不会重复落库。
    }
  }

  static String _defaultId() => 'r_${DateTime.now().microsecondsSinceEpoch}';
}
