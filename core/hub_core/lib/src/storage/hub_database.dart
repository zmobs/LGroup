import 'dart:io';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'schema.dart';

/// Hub 数据库打开/迁移/约束失败。
class HubDatabaseException implements Exception {
  const HubDatabaseException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'HubDatabaseException($code): $message';
}

/// Hub 身份（`hub_meta` 中的身份字段）。
class HubIdentity {
  const HubIdentity({
    required this.hubId,
    required this.primaryTerminalId,
    required this.epoch,
    required this.createdAt,
  });

  final String hubId;
  final String primaryTerminalId;
  final int epoch;
  final int createdAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'hubId': hubId,
    'primaryTerminalId': primaryTerminalId,
    'epoch': epoch,
    'createdAt': createdAt,
  };
}

/// 主终端本地 `hub.db`：单写者（只有 Hub daemon 打开），WAL，schema 版本走
/// `PRAGMA user_version` + `hub_meta.schema_version`。
class HubDatabase {
  HubDatabase._(this._db, this.path);

  final Database _db;
  final String path;
  int _txDepth = 0;
  bool _closed = false;

  /// 打开或创建数据库，并在单个事务内执行未应用的迁移。
  ///
  /// [migrations] 仅供迁移测试注入，生产一律用 [kHubMigrations]。
  static HubDatabase open(
    File file, {
    List<HubMigration> migrations = kHubMigrations,
  }) {
    file.parent.createSync(recursive: true);
    final db = sqlite3.open(file.path);
    try {
      db.execute('PRAGMA journal_mode=WAL');
      db.execute('PRAGMA synchronous=NORMAL');
      db.execute('PRAGMA foreign_keys=ON');
      db.execute('PRAGMA busy_timeout=5000');
      final instance = HubDatabase._(db, file.path);
      instance._migrate(migrations);
      return instance;
    } catch (_) {
      db.close();
      rethrow;
    }
  }

  /// 已应用的 schema 版本。
  int get schemaVersion => _db.userVersion;

  /// 底层连接：供同包 DAO/仓储使用；跨包调用方优先用 [transaction]/[readMeta]。
  Database get raw => _db;

  bool get isClosed => _closed;

  void _migrate(List<HubMigration> migrations) {
    final sorted = List<HubMigration>.of(
      migrations,
    )..sort((HubMigration a, HubMigration b) => a.version.compareTo(b.version));
    for (var i = 0; i < sorted.length; i++) {
      final expected = i + 1;
      if (sorted[i].version != expected) {
        throw HubDatabaseException(
          'bad_migrations',
          '迁移版本必须从 1 连续递增：期望 $expected，收到 ${sorted[i].version}',
        );
      }
    }
    final target = sorted.isEmpty ? 0 : sorted.last.version;
    final current = _db.userVersion;
    if (current > target) {
      throw HubDatabaseException(
        'schema_too_new',
        '数据库 schema 版本 $current 高于本程序支持的 $target，拒绝降级打开',
      );
    }
    for (final migration in sorted) {
      if (migration.version <= current) {
        continue;
      }
      _db.execute('BEGIN IMMEDIATE');
      try {
        for (final statement in migration.statements) {
          _db.execute(statement);
        }
        _db.userVersion = migration.version;
        _db.execute(
          'INSERT INTO hub_meta (key, value) VALUES (?, ?) '
          'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
          <Object?>['schema_version', '${migration.version}'],
        );
        _db.execute('COMMIT');
      } catch (error) {
        try {
          _db.execute('ROLLBACK');
        } catch (_) {
          // 保留原始异常。
        }
        throw HubDatabaseException(
          'migration_failed',
          'schema 迁移 v${migration.version} 失败：$error',
        );
      }
    }
  }

  /// 在事务内执行 [action]；嵌套调用使用 SAVEPOINT，异常回滚后原样抛出。
  T transaction<T>(T Function() action) {
    _ensureOpen();
    final depth = _txDepth;
    final savepoint = 'hub_sp_$depth';
    if (depth == 0) {
      _db.execute('BEGIN IMMEDIATE');
    } else {
      _db.execute('SAVEPOINT $savepoint');
    }
    _txDepth = depth + 1;
    try {
      final result = action();
      _txDepth = depth;
      if (depth == 0) {
        _db.execute('COMMIT');
      } else {
        _db.execute('RELEASE SAVEPOINT $savepoint');
      }
      return result;
    } catch (_) {
      _txDepth = depth;
      try {
        if (depth == 0) {
          _db.execute('ROLLBACK');
        } else {
          _db.execute('ROLLBACK TO SAVEPOINT $savepoint');
          _db.execute('RELEASE SAVEPOINT $savepoint');
        }
      } catch (_) {
        // 回滚失败时优先保留业务异常。
      }
      rethrow;
    }
  }

  String? readMeta(String key) {
    _ensureOpen();
    final rows = _db.select(
      'SELECT value FROM hub_meta WHERE key = ?',
      <Object?>[key],
    );
    if (rows.isEmpty) {
      return null;
    }
    return rows.first['value'] as String?;
  }

  void writeMeta(String key, String value) {
    _ensureOpen();
    _db.execute(
      'INSERT INTO hub_meta (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[key, value],
    );
  }

  Map<String, String> readAllMeta() {
    _ensureOpen();
    final rows = _db.select('SELECT key, value FROM hub_meta ORDER BY key');
    return <String, String>{
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
  }

  /// 读取或初始化 Hub 身份（`hub_id` / `primary_terminal_id` / `epoch` / `created_at`）。
  ///
  /// 幂等：已有身份不会被覆盖；只在缺失时补齐。[primaryTerminalId] 非空且当前为空时写入。
  HubIdentity ensureIdentity({String? primaryTerminalId, int? nowMs}) {
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    return transaction(() {
      var hubId = readMeta('hub_id');
      if (hubId == null || hubId.isEmpty) {
        hubId = generateHubId();
        writeMeta('hub_id', hubId);
      }
      var primary = readMeta('primary_terminal_id') ?? '';
      final provided = primaryTerminalId?.trim() ?? '';
      if (primary.isEmpty && provided.isNotEmpty) {
        primary = provided;
        writeMeta('primary_terminal_id', primary);
      }
      final epochRaw = readMeta('epoch');
      final epoch = int.tryParse(epochRaw ?? '') ?? 1;
      if (epochRaw == null) {
        writeMeta('epoch', '$epoch');
      }
      final createdAtRaw = readMeta('created_at');
      final createdAt = int.tryParse(createdAtRaw ?? '') ?? now;
      if (createdAtRaw == null) {
        writeMeta('created_at', '$createdAt');
      }
      if (readMeta('schema_version') != '$schemaVersion') {
        writeMeta('schema_version', '$schemaVersion');
      }
      return HubIdentity(
        hubId: hubId,
        primaryTerminalId: primary,
        epoch: epoch < 1 ? 1 : epoch,
        createdAt: createdAt,
      );
    });
  }

  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _db.close();
  }

  void _ensureOpen() {
    if (_closed) {
      throw const HubDatabaseException('database_closed', 'Hub 数据库已关闭');
    }
  }
}

final Random _secureRandom = Random.secure();

/// 生成 Hub 稳定 ID：`hub_` + 16 位随机字节的 hex。
String generateHubId() {
  final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
  final buffer = StringBuffer('hub_');
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
