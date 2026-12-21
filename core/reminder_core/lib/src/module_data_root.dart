import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 读取当前登录账号 id：`<data>/account/session.json` 里 `user.id`。
///
/// 只读明文部分（token 字段加密不影响）；未登录、文件损坏或没有 id 时返回 null。
/// 放在纯 Dart 包里，让 CLI、daemon 与界面用同一套规则判断账号目录。
String? readAccountId(Directory dataDirectory) {
  try {
    final file = File(p.join(dataDirectory.path, 'account', 'session.json'));
    if (!file.existsSync()) {
      return null;
    }
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) {
      return null;
    }
    final user = decoded['user'];
    if (user is! Map) {
      return null;
    }
    final raw = user['id'];
    if (raw is String) {
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (raw is num) {
      return '$raw';
    }
    return null;
  } on Object {
    return null;
  }
}

/// 把账号 id 收敛成安全的目录名；空值或 `..` 之类返回 null。
String? sanitizeAccountId(String? accountId) {
  final raw = accountId?.trim() ?? '';
  if (raw.isEmpty) {
    return null;
  }
  final safe = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (safe.isEmpty || safe == '.' || safe == '..') {
    return null;
  }
  return safe;
}

/// 账号级模块数据根目录：`<data>/modules/<accountId>`。
///
/// 未登录（没有账号 id）时**沿用数据目录本身**：历史数据原本就在
/// `<data>/reminders`、`<data>/dashboard_rules.json`，不迁移、不丢数据；
/// 登录后才切到 `modules/<accountId>/`，账号之间互不可见。
/// 需要显式指定账号时传 [accountId]；默认从 [readAccountId] 读取当前会话。
Directory moduleDataRoot(Directory dataDirectory, {String? accountId}) {
  final safe = sanitizeAccountId(accountId ?? readAccountId(dataDirectory));
  if (safe == null) {
    return dataDirectory;
  }
  return Directory(p.join(dataDirectory.path, 'modules', safe));
}
