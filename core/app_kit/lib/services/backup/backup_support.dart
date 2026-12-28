import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import '../../models/backup_models.dart';

/// 一个备份位置在内存中的引用，包含配置状态与本地目标。
class BackupDestinationRef {
  const BackupDestinationRef({
    required this.id,
    required this.kind,
    required this.name,
    required this.enabled,
    required this.configured,
    required this.connected,
    this.target,
    this.destination,
  });

  final String id;
  final BackupDestinationKind kind;
  final String name;
  final bool enabled;
  final bool configured;
  final bool connected;
  final LocalBackupTarget? target;

  /// 通用备份位置配置（新模型）；旧测试构造的 ref 可能只有 target。
  final BackupDestinationConfig? destination;

  bool get isLocal => kind == BackupDestinationKind.local;

  bool get ready => enabled && configured && connected;
}

/// 单个备份位置在本次同步中的进度。
class BackupSyncProgress {
  int uploaded = 0;
  int pending = 0;
  int completed = 0;
  int total = 0;
  String? message;
  bool active = false;
}

T? firstOrNull<T>(Iterable<T> values) => values.isEmpty ? null : values.first;

String describeBackupError(Object error) {
  if (error is BackupException) {
    return error.message;
  }
  return '$error';
}

String normalizeCredential(String value) => value.replaceAll(RegExp(r'\s'), '');

String posixDirname(String path) {
  final index = path.lastIndexOf('/');
  return index <= 0 ? '/' : path.substring(0, index);
}

String? relativeTo(String path, String root) {
  final prefix = '$root/';
  if (!path.startsWith(prefix)) {
    return null;
  }
  return path.substring(prefix.length);
}

String displayName(String relative) {
  final index = relative.lastIndexOf('/');
  return index < 0 ? relative : relative.substring(index + 1);
}

String backupStamp(DateTime time) {
  final utc = time.toUtc();
  String two(int value) => value.toString().padLeft(2, '0');
  String three(int value) => value.toString().padLeft(3, '0');
  return '${utc.year}${two(utc.month)}${two(utc.day)}T'
      '${two(utc.hour)}${two(utc.minute)}${two(utc.second)}'
      '${three(utc.millisecond)}Z';
}

DateTime? parseBackupStamp(String value) {
  final match = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})(\d{3})Z$')
      .firstMatch(value);
  if (match == null) {
    return null;
  }
  int part(int index) => int.parse(match.group(index)!);
  return DateTime.utc(
    part(1),
    part(2),
    part(3),
    part(4),
    part(5),
    part(6),
    part(7),
  ).toLocal();
}

String sha256Hex(Uint8List bytes) => crypto.sha256.convert(bytes).toString();

final RegExp _dateStemPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// 构造一个不随目录层级变化的逻辑身份：同一天 + 文件名。
///
/// `diary/2026-10-29.md` 与 `diary/2026-10-29/2026-10-29.md` 会得到同一个
/// 身份；`diary/attachments/2026-10-29/note.txt` 与
/// `diary/2026-10-29/attachments/note.txt` 同样如此。
String logicalIdentity(String key) {
  final segments = key.split('/');
  var date = '';
  for (final segment in segments) {
    final dot = segment.lastIndexOf('.');
    final stem = dot > 0 ? segment.substring(0, dot) : segment;
    if (_dateStemPattern.hasMatch(stem)) {
      date = stem;
      break;
    }
  }
  return '$date/${segments.last}';
}

/// 从「本地已消失」的 key 中找出其实只是换了路径的那些。
///
/// 只与 state 里原本不存在的新 key 配对，避免把已有文件的正常修改当成搬迁。
/// [contentHashes] 提供时先按明文哈希识别任意改名；布局迁移会改写正文，
/// 哈希不同，因此还要按「同一天 + 同名」再匹配一次。每个新 key 只能用一次。
Set<String> relocatedKeys({
  required Map<String, BackupFileEntry> files,
  required Iterable<String> missingKeys,
  required Iterable<BackupItem> newItems,
  Map<String, String>? contentHashes,
}) {
  final relocated = <String>{};
  final candidates = <BackupItem>[
    for (final item in newItems)
      if (!files.containsKey(item.key)) item,
  ];
  if (candidates.isEmpty) {
    return relocated;
  }
  final used = <String>{};
  for (final key in missingKeys) {
    final entry = files[key];
    if (entry == null) {
      continue;
    }
    BackupItem? target;
    if (contentHashes != null) {
      for (final item in candidates) {
        if (used.contains(item.key)) {
          continue;
        }
        final hash = contentHashes[item.key];
        if (hash != null && hash == entry.hash && item.size == entry.size) {
          target = item;
          break;
        }
      }
    }
    if (target == null) {
      final identity = logicalIdentity(key);
      for (final item in candidates) {
        if (!used.contains(item.key) && logicalIdentity(item.key) == identity) {
          target = item;
          break;
        }
      }
    }
    if (target != null) {
      used.add(target.key);
      relocated.add(key);
    }
  }
  return relocated;
}

/// 计算新 key 对应文件的明文哈希，用于识别内容未变的任意重命名。
///
/// 密码库和日记元数据在备份前会做快照，直接读文件对不上 state 里的哈希，
/// 这里跳过；同时只读取长度与待判定旧文件一致的文件，避免为大附件做无谓 IO。
Future<Map<String, String>> contentHashes(
  Iterable<BackupItem> items,
  Set<int> relevantSizes,
) async {
  final hashes = <String, String>{};
  if (relevantSizes.isEmpty) {
    return hashes;
  }
  for (final item in items) {
    if (item.isDatabase ||
        item.isPreEncrypted ||
        item.kind == BackupItemKind.metadata ||
        item.kind == BackupItemKind.albumDatabase ||
        item.kind == BackupItemKind.libraryDatabase ||
        !relevantSizes.contains(item.size)) {
      continue;
    }
    try {
      hashes[item.key] = sha256Hex(await File(item.localPath).readAsBytes());
    } catch (_) {
      // 文件在扫描后消失或不可读时跳过，身份匹配仍可兜底。
    }
  }
  return hashes;
}
