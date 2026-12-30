import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import 'app_paths.dart';
import 'contact_migration.dart';

enum DatabaseFileState {
  /// No database file exists yet, a fresh encrypted database can be created.
  missing,

  /// The file is a regular unencrypted SQLite database that needs migration.
  plaintext,

  /// The file is already encrypted with SQLCipher.
  encrypted,
}

/// 数据目录里的主库版本高于当前应用支持的版本。
///
/// 旧应用打开新 schema 可能丢列/写坏数据，必须显式拒绝并提示升级。
class DatabaseVersionException implements Exception {
  const DatabaseVersionException({
    required this.dataVersion,
    required this.appVersion,
  });

  final int dataVersion;
  final int appVersion;

  String get message =>
      '数据目录中的数据库版本（$dataVersion）高于当前应用支持的版本'
      '（$appVersion），请升级应用后再打开';

  @override
  String toString() => message;
}

class AppDatabase {
  AppDatabase._();

  static const String _plaintextHeader = 'SQLite format 3\u0000';

  /// 当前主库 schema 版本。新增迁移步骤时同时递增它。
  static const int schemaVersion = 11;

  static Future<DatabaseFileState> inspectFile(AppPaths paths) async {
    if (paths.migrateLegacy) {
      await _migrateLegacyDatabase(paths.databaseFile);
    }

    final file = paths.databaseFile;
    if (!await file.exists()) {
      return DatabaseFileState.missing;
    }

    final header = await _readHeader(file);
    if (header.isEmpty) {
      return DatabaseFileState.missing;
    }
    if (header == _plaintextHeader) {
      return DatabaseFileState.plaintext;
    }
    return DatabaseFileState.encrypted;
  }

  static Future<Database> open(
    AppPaths paths, {
    required String password,
    bool migratePlaintext = false,
  }) async {
    await paths.dataDirectory.create(recursive: true);
    final databasePath = paths.databaseFile.path;

    if (paths.migrateLegacy) {
      await _migrateLegacyDatabase(paths.databaseFile);
    }

    if (migratePlaintext) {
      await _encryptPlaintextDatabase(paths.databaseFile, password);
    }

    // 不再缓存静态连接：连接的生命周期归 VaultSession 所有，避免锁箱后
    // 这里还留着一个指向已关闭/旧目录数据库的句柄。同路径的重复打开由
    // sqflite 的 singleInstance 合并。
    return databaseFactory.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
        onDowngrade: _onDowngrade,
        onConfigure: (db) => _applyKey(db, password),
      ),
    );
  }

  static Future<void> _applyKey(Database db, String password) async {
    await db.execute('PRAGMA key = ${_sqlString(password)}');
  }

  static Future<void> _encryptPlaintextDatabase(
    File file,
    String password,
  ) async {
    final backup = File('${file.path}.plaintext');
    const sidecarSuffixes = ['-wal', '-shm'];

    if (await backup.exists()) {
      await backup.delete();
    }

    await file.rename(backup.path);
    for (final suffix in sidecarSuffixes) {
      final sidecar = File('${file.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.rename('${backup.path}$suffix');
      }
    }

    Database? plaintext;
    try {
      plaintext = await databaseFactory.openDatabase(backup.path);
      final attach =
          'ATTACH DATABASE ${_sqlString(file.path)} '
          'AS encrypted KEY ${_sqlString(password)}';
      await plaintext.execute(attach);
      await plaintext.execute("SELECT sqlcipher_export('encrypted')");
      await plaintext.execute('DETACH DATABASE encrypted');
      await plaintext.close();
      plaintext = null;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'AppDatabase',
        '数据库加密失败，正在回滚备份：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      if (plaintext != null && plaintext.isOpen) {
        await plaintext.close();
      }
      await _restoreBackup(file, backup, sidecarSuffixes);
      rethrow;
    }

    if (await backup.exists()) {
      await backup.delete();
    }
    for (final suffix in sidecarSuffixes) {
      final sidecar = File('${backup.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.delete();
      }
    }
  }

  static Future<void> _restoreBackup(
    File target,
    File backup,
    List<String> sidecarSuffixes,
  ) async {
    if (!await backup.exists()) {
      return;
    }
    if (await target.exists()) {
      await target.delete();
    }
    await backup.rename(target.path);
    for (final suffix in sidecarSuffixes) {
      final sidecar = File('${backup.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.rename('${target.path}$suffix');
      }
    }
  }

  static Future<void> _migrateLegacyDatabase(File target) async {
    if (await target.exists()) {
      return;
    }

    try {
      final legacyDirectory = await getApplicationSupportDirectory();
      final legacyFile = File(p.join(legacyDirectory.path, 'do_builder.db'));
      if (!await legacyFile.exists()) {
        return;
      }

      await target.parent.create(recursive: true);
      await legacyFile.copy(target.path);
      for (final suffix in const ['-wal', '-shm']) {
        final sidecar = File('${legacyFile.path}$suffix');
        if (await sidecar.exists()) {
          await sidecar.copy('${target.path}$suffix');
        }
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'AppDatabase',
        '迁移旧数据库文件失败：${target.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }
  }

  static Future<String> _readHeader(File file) async {
    final handle = await file.open();
    try {
      final bytes = await handle.read(16);
      return String.fromCharCodes(bytes);
    } finally {
      await handle.close();
    }
  }

  static String _sqlString(String value) => "'${value.replaceAll("'", "''")}'";

  static Future<void> _onCreate(Database db, int version) => createSchema(db);

  static Future<void> _onUpgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    // 主库早期的 schema 演进没有逐版本脚本，统一用幂等的“补表/补列/删列”
    // 收敛；从 v7 起按版本号递增，后续新增迁移只允许追加步骤。
    for (var version = oldVersion + 1; version <= newVersion; version++) {
      await _migrateTo(db, version);
    }
    // 兜底对账：任何历史版本最终都要满足当前完整 schema。
    await createSchema(db);
  }

  static Future<void> _migrateTo(Database db, int version) async {
    switch (version) {
      case 2:
        await _ensureContactColumns(db);
        break;
      case 3:
        await _ensureCredentialColumns(db);
        break;
      case 4:
        // 旧 `vault_site_keys` 表已在 v11 删除，这里不再补建。
        break;
      case 5:
        await _dropAuthJsonColumn(db);
        break;
      case 6:
        await _migrateLegacyContacts(db);
        break;
      case 7:
        await createSchema(db);
        break;
      case 8:
        await _createGroupsTable(db);
        break;
      case 9:
        // `vault_site_keys.kind` 随旧站点身份一并移除，不再补列。
        break;
      case 10:
        await _ensureOwnerPluginColumn(db);
        break;
      case 11:
        await _createPluginStoreTables(db);
        await db.execute('DROP TABLE IF EXISTS vault_site_keys');
        break;
      default:
        // 未知版本不做破坏性动作，交给上面的 createSchema 对账。
        break;
    }
  }

  /// 数据库版本比当前应用新：明确拒绝，避免旧版本把新 schema 写坏。
  static Future<void> _onDowngrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    throw DatabaseVersionException(
      dataVersion: oldVersion,
      appVersion: newVersion,
    );
  }

  static Future<void> createSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS password_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        username TEXT NOT NULL DEFAULT '',
        password TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        phone TEXT NOT NULL DEFAULT '',
        email TEXT NOT NULL DEFAULT '',
        website TEXT NOT NULL DEFAULT '',
        group_name TEXT NOT NULL DEFAULT '',
        options TEXT NOT NULL DEFAULT '[]',
        owner_plugin TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await _dropAuthJsonColumn(db);
    await _ensureContactColumns(db);
    await _ensureCredentialColumns(db);
    await _ensureOwnerPluginColumn(db);
    await _migrateLegacyContacts(db);
    await _createGroupsTable(db);
    await _createPluginStoreTables(db);
    // 旧站点身份表已下线；对账时显式清理，避免历史库残留。
    await db.execute('DROP TABLE IF EXISTS vault_site_keys');
  }

  /// 用户自建的凭据分组目录。
  ///
  /// 分组名同时以 `password_entries.group_name` 落在凭据上；这张表让空分组
  /// （还没添加任何凭据的分组）也能持久保存。整库做一致性快照备份，因此
  /// 本表随库一起备份与恢复，不另外参与备份扫描。
  static Future<void> _createGroupsTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS vault_groups (
        name TEXT PRIMARY KEY,
        created_at INTEGER NOT NULL
      )
    ''');
  }

  /// 插件专属的保险箱加密空间。
  ///
  /// 整库由 SQLCipher 加密，锁箱后不可读、随备份走。`vault_plugin_store` 按
  /// `(plugin_id, key)` 存插件的任意文本数据；`vault_plugin_keys` 存插件名下的
  /// Ed25519 身份依据，私钥只在本表由宿主读取，永不返回给插件。
  static Future<void> _createPluginStoreTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS vault_plugin_store (
        plugin_id TEXT NOT NULL,
        key TEXT NOT NULL,
        value TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (plugin_id, key)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS vault_plugin_keys (
        id TEXT PRIMARY KEY,
        plugin_id TEXT NOT NULL,
        label TEXT NOT NULL DEFAULT '',
        target TEXT NOT NULL DEFAULT '',
        target_kind TEXT NOT NULL DEFAULT 'web',
        public_key TEXT NOT NULL DEFAULT '',
        private_key TEXT NOT NULL DEFAULT '',
        require_confirm INTEGER NOT NULL DEFAULT 1,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  /// 删除历史遗留的 `auth_json` 列。
  ///
  /// 「授权配置（供程序调用）」已下线，该列不再被任何代码读写。新库建表已不含它；
  /// `CREATE TABLE IF NOT EXISTS` 不会改动已存在的表，所以老库要显式 `DROP COLUMN`。
  /// `auth_json` 是无索引、无约束引用的普通列，可直接删除；重复执行安全。
  static Future<void> _dropAuthJsonColumn(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    final exists = columns.any((row) => row['name'] == 'auth_json');
    if (!exists) {
      return;
    }
    await db.execute('ALTER TABLE password_entries DROP COLUMN auth_json');
  }

  /// 给旧库补 `phone` / `email` / `website` 三列。
  ///
  /// 这三列把原先混在 `username` 里的账号、手机号、邮箱拆开，并新增网站主页。
  /// 同样因为 `CREATE TABLE IF NOT EXISTS` 不补列，必须显式 `ALTER TABLE`。
  static Future<void> _ensureContactColumns(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    if (columns.isEmpty) {
      return;
    }
    final existing = columns.map((row) => row['name'] as String).toSet();
    for (final name in const ['phone', 'email', 'website']) {
      if (existing.contains(name)) {
        continue;
      }
      await db.execute(
        "ALTER TABLE password_entries "
        "ADD COLUMN $name TEXT NOT NULL DEFAULT ''",
      );
    }
  }

  /// 给旧库补 `group_name` / `options` 两列。
  ///
  /// `group_name` 是用户自建的凭据分组（空串 = 未分组）；`options` 存自定义
  /// key-value 选项的 JSON 数组（历史数据可能带已退役的 external 字段，读出时忽略）。老库补列后已有行分别
  /// 落在「未分组」与「无选项」，重复执行安全。
  static Future<void> _ensureCredentialColumns(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    if (columns.isEmpty) {
      return;
    }
    final existing = columns.map((row) => row['name'] as String).toSet();
    if (!existing.contains('group_name')) {
      await db.execute(
        "ALTER TABLE password_entries "
        "ADD COLUMN group_name TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!existing.contains('options')) {
      await db.execute(
        "ALTER TABLE password_entries "
        "ADD COLUMN options TEXT NOT NULL DEFAULT '[]'",
      );
    }
  }

  static Future<void> _ensureOwnerPluginColumn(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    if (columns.isEmpty) {
      return;
    }
    final existing = columns.map((row) => row['name'] as String).toSet();
    if (!existing.contains('owner_plugin')) {
      await db.execute(
        "ALTER TABLE password_entries "
        "ADD COLUMN owner_plugin TEXT NOT NULL DEFAULT ''",
      );
    }
  }

  /// 把旧库里混在 `username` 的邮箱、手机号归位到各自的列。
  ///
  /// 只处理「邮箱与手机号都还是空」的条目，猜不出类型的值原样留在 `username`，
  /// 由用户自己挪。重复执行不会二次搬家。
  static Future<void> _migrateLegacyContacts(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    if (columns.isEmpty) {
      return;
    }
    final names = columns.map((row) => row['name'] as String).toSet();
    if (!names.contains('email') || !names.contains('phone')) {
      return;
    }

    final rows = await db.query(
      'password_entries',
      columns: ['id', 'username'],
      where: "username <> '' AND email = '' AND phone = ''",
    );
    for (final row in rows) {
      final id = row['id'];
      final value = (row['username'] as String? ?? '').trim();
      if (id is! int || value.isEmpty) {
        continue;
      }
      final kind = classifyLegacyContact(value);
      if (kind == LegacyContactKind.account) {
        continue;
      }
      final updates = kind == LegacyContactKind.email
          ? <String, Object?>{'username': '', 'email': value}
          : <String, Object?>{'username': '', 'phone': value};
      await db.update(
        'password_entries',
        updates,
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }
}
