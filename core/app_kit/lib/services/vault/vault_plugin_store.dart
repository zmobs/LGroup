import 'dart:convert';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 插件在保险箱里的一条 key-value 加密数据（不含 value 明文）。
class VaultPluginStoreEntry {
  const VaultPluginStoreEntry({
    required this.key,
    required this.valueBytes,
    required this.createdAt,
    required this.updatedAt,
  });

  final String key;
  final int valueBytes;
  final DateTime createdAt;
  final DateTime updatedAt;
}

/// 插件名下的保险箱数据用量：KV 条数与身份依据条数。
class VaultPluginUsage {
  const VaultPluginUsage({
    required this.pluginId,
    required this.storeEntries,
    required this.keyEntries,
  });

  final String pluginId;
  final int storeEntries;
  final int keyEntries;

  int get totalEntries => storeEntries + keyEntries;
}

/// 插件专属的保险箱加密 key-value 存储。
///
/// 整库由 SQLCipher 加密，锁箱后不可读、随备份走；读写一律按 `pluginId`
/// 隔离，调用方不得传入别人的 `pluginId`。所有方法都要求 `pluginId` 来自
/// 调用上下文。
class VaultPluginStoreRepository {
  VaultPluginStoreRepository(this._db);

  final Database _db;

  static const int maxKeyLength = 128;
  static const int maxValueBytes = 1024 * 1024;

  static void validateKey(String key) {
    if (key.isEmpty) {
      throw ArgumentError('key 不能为空');
    }
    if (key.length > maxKeyLength) {
      throw ArgumentError('key 长度不能超过 $maxKeyLength');
    }
  }

  static void validateValue(String value) {
    if (utf8.encode(value).length > maxValueBytes) {
      throw ArgumentError('value 超过 $maxValueBytes 字节上限');
    }
  }

  Future<String?> get(String pluginId, String key) async {
    validateKey(key);
    final rows = await _db.query(
      'vault_plugin_store',
      columns: ['value'],
      where: 'plugin_id = ? AND key = ?',
      whereArgs: [pluginId, key],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return rows.first['value'] as String? ?? '';
  }

  Future<void> set(String pluginId, String key, String value) async {
    validateKey(key);
    validateValue(value);
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = await _db.query(
      'vault_plugin_store',
      columns: ['created_at'],
      where: 'plugin_id = ? AND key = ?',
      whereArgs: [pluginId, key],
      limit: 1,
    );
    if (existing.isEmpty) {
      await _db.insert('vault_plugin_store', <String, Object?>{
        'plugin_id': pluginId,
        'key': key,
        'value': value,
        'created_at': now,
        'updated_at': now,
      });
      return;
    }
    await _db.update(
      'vault_plugin_store',
      <String, Object?>{'value': value, 'updated_at': now},
      where: 'plugin_id = ? AND key = ?',
      whereArgs: [pluginId, key],
    );
  }

  Future<bool> delete(String pluginId, String key) async {
    validateKey(key);
    final count = await _db.delete(
      'vault_plugin_store',
      where: 'plugin_id = ? AND key = ?',
      whereArgs: [pluginId, key],
    );
    return count > 0;
  }

  /// 只回条目摘要（key / 字节数 / 时间），不回 value，避免批量拉出敏感值。
  Future<List<VaultPluginStoreEntry>> listKeys(String pluginId) async {
    final rows = await _db.query(
      'vault_plugin_store',
      columns: ['key', 'value', 'created_at', 'updated_at'],
      where: 'plugin_id = ?',
      whereArgs: [pluginId],
      orderBy: 'key ASC',
    );
    return <VaultPluginStoreEntry>[
      for (final row in rows)
        VaultPluginStoreEntry(
          key: row['key'] as String? ?? '',
          valueBytes: utf8.encode(row['value'] as String? ?? '').length,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            row['created_at'] as int? ?? 0,
          ),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            row['updated_at'] as int? ?? 0,
          ),
        ),
    ];
  }

  Future<int> clearPlugin(String pluginId) {
    return _db.delete(
      'vault_plugin_store',
      where: 'plugin_id = ?',
      whereArgs: [pluginId],
    );
  }

  /// 各插件的数据用量，供保险箱「插件存储」区块展示。
  Future<List<VaultPluginUsage>> usages() async {
    final storeCounts = <String, int>{};
    final keyCounts = <String, int>{};
    final storeRows = await _db.rawQuery(
      'SELECT plugin_id, COUNT(*) AS n FROM vault_plugin_store GROUP BY plugin_id',
    );
    for (final row in storeRows) {
      storeCounts[row['plugin_id'] as String? ?? ''] = row['n'] as int? ?? 0;
    }
    final keyRows = await _db.rawQuery(
      'SELECT plugin_id, COUNT(*) AS n FROM vault_plugin_keys GROUP BY plugin_id',
    );
    for (final row in keyRows) {
      keyCounts[row['plugin_id'] as String? ?? ''] = row['n'] as int? ?? 0;
    }
    final ids = <String>{...storeCounts.keys, ...keyCounts.keys}..remove('');
    final sorted = ids.toList()..sort();
    return <VaultPluginUsage>[
      for (final id in sorted)
        VaultPluginUsage(
          pluginId: id,
          storeEntries: storeCounts[id] ?? 0,
          keyEntries: keyCounts[id] ?? 0,
        ),
    ];
  }
}
