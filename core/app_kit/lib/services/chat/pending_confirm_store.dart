import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';

/// 一条确认卡的本机处置记录。
class PendingConfirmEntry {
  const PendingConfirmEntry({
    this.untilMs = 0,
    this.response,
    this.attempts = 0,
  });

  /// 时间戳（毫秒）：`response == null` 时是稍后重弹时间；否则是下次重试时间。
  final int untilMs;

  /// 已表态但尚未确认送达的批准/拒绝结果；null 表示只是「稍后」。
  final bool? response;

  /// 已重发次数；超过上限仍未被服务端收口时重新弹框让用户处理。
  final int attempts;

  factory PendingConfirmEntry.fromJson(Object? raw) {
    if (raw is! Map) {
      return const PendingConfirmEntry();
    }
    return PendingConfirmEntry(
      untilMs: raw['untilMs'] is num ? (raw['untilMs'] as num).toInt() : 0,
      response: raw['response'] is bool ? raw['response'] as bool : null,
      attempts: raw['attempts'] is num ? (raw['attempts'] as num).toInt() : 0,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'untilMs': untilMs,
    'response': response,
    'attempts': attempts,
  };
}

/// 待确认权限请求的本机状态存储：`<数据目录>/chat_pending_confirms.json`。
///
/// 只存「稍后重弹」与「已表态待送达」两类本机状态，确认卡本身仍以服务端
/// `ready.pendingConfirms` 为准；重启/重连后据此避免重复弹窗并补发表态。
class PendingConfirmStore {
  PendingConfirmStore([Directory? dataDirectory])
    : _dataDirectory = dataDirectory;

  final Directory? _dataDirectory;
  final Map<String, PendingConfirmEntry> _entries =
      <String, PendingConfirmEntry>{};

  File? get file {
    final directory = _dataDirectory;
    if (directory == null) {
      return null;
    }
    return File(p.join(directory.path, 'chat_pending_confirms.json'));
  }

  Map<String, PendingConfirmEntry> get entries =>
      Map<String, PendingConfirmEntry>.unmodifiable(_entries);

  PendingConfirmEntry? entryFor(String id) => _entries[id];

  Future<void> load() async {
    _entries.clear();
    final target = file;
    if (target == null) {
      return;
    }
    try {
      if (!await target.exists()) {
        return;
      }
      final decoded = jsonDecode(await target.readAsString());
      if (decoded is! Map) {
        return;
      }
      for (final item in decoded.entries) {
        final key = item.key;
        if (key is String && key.isNotEmpty) {
          _entries[key] = PendingConfirmEntry.fromJson(item.value);
        }
      }
    } on FormatException {
      // 坏文件按无记录处理，确认卡本身仍由服务端补发。
    } on FileSystemException {
      // 读不到同样不影响主流程。
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        'PendingConfirm',
        '读取待确认状态失败：${target.path}',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> setSnooze(String id, DateTime until) {
    return _put(id, PendingConfirmEntry(untilMs: until.millisecondsSinceEpoch));
  }

  Future<void> setResponse(
    String id, {
    required bool approved,
    required DateTime retryAt,
    int attempts = 0,
  }) {
    return _put(
      id,
      PendingConfirmEntry(
        untilMs: retryAt.millisecondsSinceEpoch,
        response: approved,
        attempts: attempts,
      ),
    );
  }

  Future<void> clear(String id) async {
    if (_entries.remove(id) == null) {
      return;
    }
    await save();
  }

  /// 清掉已处理/已不存在的确认卡记录。
  Future<void> retainOnly(Set<String> ids) async {
    final before = _entries.length;
    _entries.removeWhere((id, _) => !ids.contains(id));
    if (_entries.length == before) {
      return;
    }
    await save();
  }

  Future<void> _put(String id, PendingConfirmEntry entry) async {
    if (id.isEmpty) {
      return;
    }
    _entries[id] = entry;
    await save();
  }

  Future<void> save() async {
    final target = file;
    if (target == null) {
      return;
    }
    try {
      await target.parent.create(recursive: true);
      final temporary = File('${target.path}.tmp');
      await temporary.writeAsString(
        jsonEncode(<String, Object?>{
          for (final entry in _entries.entries) entry.key: entry.value.toJson(),
        }),
        flush: true,
      );
      if (await target.exists()) {
        await target.delete();
      }
      await temporary.rename(target.path);
    } on FileSystemException catch (error, stackTrace) {
      AppLogger.instance.warn(
        'PendingConfirm',
        '保存待确认状态失败：${target.path}',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}
