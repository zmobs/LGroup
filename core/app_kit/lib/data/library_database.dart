import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/library_bucket.dart';
import '../models/library_group.dart';
import '../models/library_item.dart';
import 'library_type_rules.dart';
import 'workspace_database.dart';

/// 资料库元数据：落在宿主明文工作库 `workspace.db` 的 `items` / `groups` /
/// `type_rules` / `library_meta` 表。
///
/// 它是明文库（与旧相册一致），未解锁保险箱也能访问；备份时由备份流程加密。
///
/// v3：去掉 `space` / `folder_type` / `system_key` 与多对多的 `group_items`，
/// 改为「四个分类桶（由全局后缀规则决定）+ 跨桶共享的单归属文件夹」。
class LibraryDatabase {
  LibraryDatabase(this._directory);

  static const int schemaVersion = 4;

  final Directory _directory;
  Database? _db;
  WorkspaceLease? _lease;

  Future<Database> open() async {
    final existing = _db;
    if (existing != null) {
      return existing;
    }
    await _directory.create(recursive: true);
    final lease = await WorkspaceDatabase.instance.acquire(
      WorkspaceDomainRequest(
        directory: _directory,
        domain: 'library',
        version: schemaVersion,
        onCreate: _createFreshSchema,
        onUpgrade: _upgradeSchema,
        legacyFile: File(p.join(_directory.path, 'library.db')),
        openLegacy: _openLegacy,
        legacyTableRenames: const <String, String>{'app_meta': 'library_meta'},
      ),
    );
    _lease = lease;
    _db = lease.database;
    await ensureTypeRules(lease.database);
    return lease.database;
  }

  Future<void> close() async {
    final lease = _lease;
    _lease = null;
    _db = null;
    await lease?.close();
  }

  static Future<void> _createFreshSchema(DatabaseExecutor db) async {
    await createSchema(db);
    await ensureTypeRules(db);
  }

  static Future<void> _upgradeSchema(
    DatabaseExecutor db,
    int oldVersion,
    int newVersion,
  ) async {
    if (oldVersion < 2) {
      await _upgradeToV2(db);
    }
    if (oldVersion < 3) {
      await _migrateToV3(db);
    }
    if (oldVersion < 4) {
      await _migrateToV4(db);
    }
    await ensureTypeRules(db);
  }

  static Future<Database?> _openLegacy(File legacyFile) async {
    if (!await legacyFile.exists()) {
      return null;
    }
    return openDatabase(
      legacyFile.path,
      version: schemaVersion,
      onCreate: (db, version) async {
        await createSchema(db);
        await ensureTypeRules(db);
      },
      onUpgrade: _upgradeSchema,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onOpen: (db) async {
        await ensureTypeRules(db);
      },
    );
  }

  static Future<void> createSchema(DatabaseExecutor db) async {
    await _createItemsTable(db);
    await _createGroupsTable(db);
    await db.execute('''
      CREATE TABLE type_rules (
        extension  TEXT PRIMARY KEY,
        bucket     TEXT NOT NULL
                   CHECK (bucket IN ('photo','video','document','attachment')),
        locked     INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE library_meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await _createIndexes(db);
    await _createVisibilityIndexes(db);
  }

  /// 共享条目全局按内容去重；插件私有条目只在同一插件的沙盒内去重，
  /// 不同插件的同名同内容文件互不影响。
  static Future<void> _createVisibilityIndexes(DatabaseExecutor db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_owner ON items(owner_plugin)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_visibility ON items(visibility)',
    );
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_items_shared_sha ON items(sha256) '
      "WHERE visibility = 'shared'",
    );
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_items_private_sha '
      'ON items(owner_plugin, sha256) '
      "WHERE visibility = 'private' AND owner_plugin <> ''",
    );
  }

  static Future<void> _createItemsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE items (
        id            TEXT PRIMARY KEY,
        sha256        TEXT NOT NULL,
        bucket        TEXT NOT NULL
                      CHECK (bucket IN ('photo','video','document','attachment')),
        extension     TEXT NOT NULL DEFAULT '',
        media_kind    TEXT NOT NULL,
        file_name     TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        mime          TEXT NOT NULL DEFAULT '',
        size_bytes    INTEGER NOT NULL DEFAULT 0,
        width         INTEGER NOT NULL DEFAULT 0,
        height        INTEGER NOT NULL DEFAULT 0,
        duration_ms   INTEGER NOT NULL DEFAULT 0,
        taken_at      INTEGER NOT NULL DEFAULT 0,
        imported_at   INTEGER NOT NULL,
        source_path   TEXT NOT NULL DEFAULT '',
        source_kind   TEXT NOT NULL DEFAULT '',
        note          TEXT NOT NULL DEFAULT '',
        favorite      INTEGER NOT NULL DEFAULT 0,
        folder_id     TEXT,
        owner_plugin  TEXT NOT NULL DEFAULT '',
        visibility    TEXT NOT NULL DEFAULT 'shared'
                      CHECK (visibility IN ('private','shared'))
      )
    ''');
  }

  static Future<void> _createGroupsTable(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE groups (
        id            TEXT PRIMARY KEY,
        name          TEXT NOT NULL,
        note          TEXT NOT NULL DEFAULT '',
        cover_item_id TEXT,
        sort_order    INTEGER NOT NULL DEFAULT 0,
        parent_id     TEXT,
        created_at    INTEGER NOT NULL,
        updated_at    INTEGER NOT NULL
      )
    ''');
    // 根目录也要参与同名去重，所以用表达式索引（SQLite 唯一索引把 NULL 当互不相等）。
    await db.execute(
      'CREATE UNIQUE INDEX idx_groups_sibling_name '
      "ON groups(COALESCE(parent_id, ''), name COLLATE NOCASE)",
    );
  }

  static Future<void> _createIndexes(DatabaseExecutor db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_imported '
      'ON items(imported_at DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_kind ON items(media_kind)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_bucket ON items(bucket)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_extension ON items(extension)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_source ON items(source_path)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_folder ON items(folder_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_groups_parent ON groups(parent_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_type_rules_bucket ON type_rules(bucket)',
    );
  }

  /// 补齐内置后缀规则；用户改过的行保持原样（`INSERT OR IGNORE`）。
  static Future<void> ensureTypeRules(DatabaseExecutor db) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final rule in LibraryTypeRules.defaultRules()) {
      await db.insert('type_rules', <String, Object?>{
        'extension': rule.extension,
        'bucket': rule.bucket.databaseValue,
        'locked': rule.locked ? 1 : 0,
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
    // 图片/视频的锁定标记始终以代码为准，避免旧库里被改坏。
    await db.execute(
      'UPDATE type_rules SET locked = 1 WHERE extension IN ($_lockedPlaceholders)',
      _lockedExtensions.toList(),
    );
  }

  static final Set<String> _lockedExtensions = <String>{
    for (final entry in LibraryTypeRules.builtinBuckets.entries)
      if (LibraryTypeRules.isLockedExtension(entry.key)) entry.key,
  };

  static final String _lockedPlaceholders = List<String>.filled(
    _lockedExtensions.length,
    '?',
  ).join(',');

  // ---------------------------------------------------------------------------
  // 规则表
  // ---------------------------------------------------------------------------

  Future<LibraryTypeRules> typeRules() async {
    final db = await open();
    final rows = await db.query('type_rules');
    return LibraryTypeRules(<String, LibraryTypeRule>{
      for (final row in rows)
        row['extension']! as String: LibraryTypeRule(
          extension: row['extension']! as String,
          bucket: LibraryBucket.fromDatabase(row['bucket']! as String),
          locked: (row['locked'] as int? ?? 0) != 0,
        ),
    });
  }

  /// 写入一条规则并把该后缀的条目整体搬到新桶，返回受影响的条目数。
  Future<int> applyTypeRule(LibraryTypeRule rule) async {
    final db = await open();
    return db.transaction((txn) async {
      await txn.insert('type_rules', <String, Object?>{
        'extension': rule.extension,
        'bucket': rule.bucket.databaseValue,
        'locked': rule.locked ? 1 : 0,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return txn.update(
        'items',
        <String, Object?>{'bucket': rule.bucket.databaseValue},
        where: 'extension = ?',
        whereArgs: [rule.extension],
      );
    });
  }

  /// 删除自定义规则，该后缀的条目回落到「其他附件」，返回受影响的条目数。
  Future<int> removeTypeRule(String extension) async {
    final db = await open();
    return db.transaction((txn) async {
      await txn.delete(
        'type_rules',
        where: 'extension = ?',
        whereArgs: [extension],
      );
      return txn.update(
        'items',
        <String, Object?>{'bucket': LibraryBucket.attachment.databaseValue},
        where: 'extension = ?',
        whereArgs: [extension],
      );
    });
  }

  Future<int> countItemsForExtension(String extension) async {
    final db = await open();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM items WHERE extension = ?',
      [extension],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  // ---------------------------------------------------------------------------
  // 条目
  // ---------------------------------------------------------------------------

  Future<List<LibraryItem>> allItems() async {
    final db = await open();
    final rows = await db.query('items', orderBy: 'imported_at DESC, id DESC');
    return [for (final row in rows) LibraryItem.fromMap(row)];
  }

  Future<LibraryItem?> itemById(String id) async {
    final db = await open();
    final rows = await db.query(
      'items',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : LibraryItem.fromMap(rows.first);
  }

  Future<LibraryItem?> itemBySha256(
    String sha256, {
    String ownerPlugin = '',
    LibraryItemVisibility visibility = LibraryItemVisibility.shared,
  }) async {
    final db = await open();
    final List<Map<String, Object?>> rows;
    if (visibility == LibraryItemVisibility.private) {
      rows = await db.query(
        'items',
        where: "sha256 = ? AND visibility = 'private' AND owner_plugin = ?",
        whereArgs: [sha256, ownerPlugin],
        limit: 1,
      );
    } else {
      rows = await db.query(
        'items',
        where: "sha256 = ? AND visibility = 'shared'",
        whereArgs: [sha256],
        limit: 1,
      );
    }
    return rows.isEmpty ? null : LibraryItem.fromMap(rows.first);
  }

  Future<LibraryItem?> itemBySourcePath(String path) async {
    final db = await open();
    final rows = await db.query(
      'items',
      where: 'source_path = ?',
      whereArgs: [path],
      limit: 1,
    );
    return rows.isEmpty ? null : LibraryItem.fromMap(rows.first);
  }

  Future<void> insertItem(LibraryItem item) async {
    final db = await open();
    await db.insert(
      'items',
      item.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> updateItem(LibraryItem item) async {
    final db = await open();
    await db.update(
      'items',
      item.toMap(),
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<void> deleteItem(String id) async {
    final db = await open();
    await db.transaction((txn) async {
      await txn.update(
        'groups',
        {'cover_item_id': null},
        where: 'cover_item_id = ?',
        whereArgs: [id],
      );
      await txn.delete('items', where: 'id = ?', whereArgs: [id]);
    });
  }

  // ---------------------------------------------------------------------------
  // 文件夹
  // ---------------------------------------------------------------------------

  Future<List<LibraryGroup>> allGroups() async {
    final db = await open();
    final rows = await db.query('groups', orderBy: 'sort_order, created_at');
    return [for (final row in rows) LibraryGroup.fromMap(row)];
  }

  Future<List<String>> childFolderIds(String parentId) async {
    final db = await open();
    final rows = await db.query(
      'groups',
      columns: ['id'],
      where: 'parent_id = ?',
      whereArgs: [parentId],
    );
    return [for (final row in rows) row['id']! as String];
  }

  Future<LibraryGroup?> groupById(String id) async {
    final db = await open();
    final rows = await db.query(
      'groups',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : LibraryGroup.fromMap(rows.first);
  }

  Future<void> insertGroup(LibraryGroup group) async {
    final db = await open();
    await db.insert(
      'groups',
      group.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<void> updateGroup(LibraryGroup group) async {
    final db = await open();
    await db.update(
      'groups',
      group.toMap(),
      where: 'id = ?',
      whereArgs: [group.id],
    );
  }

  Future<void> deleteGroup(String id) async {
    final db = await open();
    await db.transaction((txn) async {
      await txn.update(
        'items',
        {'folder_id': null},
        where: 'folder_id = ?',
        whereArgs: [id],
      );
      await txn.delete('groups', where: 'id = ?', whereArgs: [id]);
    });
  }

  // ---------------------------------------------------------------------------
  // meta
  // ---------------------------------------------------------------------------

  Future<String?> readMeta(String key) async {
    final db = await open();
    final rows = await db.query(
      'library_meta',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> writeMeta(String key, String value) async {
    final db = await open();
    await db.insert('library_meta', <String, Object?>{
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ---------------------------------------------------------------------------
  // v2 → v3
  // ---------------------------------------------------------------------------

  static const List<String> _oldIndexes = <String>[
    'idx_items_imported',
    'idx_items_kind',
    'idx_items_space',
    'idx_items_source',
    'idx_items_folder',
    'idx_groups_name',
    'idx_groups_system',
    'idx_groups_space',
    'idx_groups_parent',
    'idx_group_items_group',
    'idx_group_items_item',
  ];

  static Future<void> _upgradeToV2(DatabaseExecutor db) async {
    await db.execute('ALTER TABLE groups ADD COLUMN parent_id TEXT');
    await db.execute(
      "ALTER TABLE groups ADD COLUMN folder_type TEXT NOT NULL DEFAULT 'any'",
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_groups_parent ON groups(parent_id)',
    );
    await db.execute('ALTER TABLE items ADD COLUMN folder_id TEXT');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_items_folder ON items(folder_id)',
    );
  }

  static Future<void> _migrateToV3(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE type_rules (
        extension  TEXT PRIMARY KEY,
        bucket     TEXT NOT NULL
                   CHECK (bucket IN ('photo','video','document','attachment')),
        locked     INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL
      )
    ''');
    await ensureTypeRules(db);
    final now = DateTime.now().millisecondsSinceEpoch;

    // 1. 旧的多对多分组成员折叠成单归属：只补 folder_id 为空的条目，
    //    同一条目属于多个用户分组时取 sort_order 最小、再 created_at 最早的那个。
    final hasGroupItems = await _tableExists(db, 'group_items');
    if (hasGroupItems) {
      await db.execute('''
        UPDATE items SET folder_id = (
          SELECT gi.group_id
          FROM group_items gi
          JOIN groups g ON g.id = gi.group_id
          WHERE gi.item_id = items.id AND g.system_key IS NULL
          ORDER BY g.sort_order, g.created_at
          LIMIT 1
        )
        WHERE folder_id IS NULL AND EXISTS (
          SELECT 1
          FROM group_items gi
          JOIN groups g ON g.id = gi.group_id
          WHERE gi.item_id = items.id AND g.system_key IS NULL
        )
      ''');
    }

    // 2. 去掉旧索引，重建 items（space → bucket + extension）。
    for (final name in _oldIndexes) {
      await db.execute('DROP INDEX IF EXISTS $name');
    }
    final rules = await _loadRules(db);
    final oldItems = await db.query('items');
    await db.execute('ALTER TABLE items RENAME TO items_v2');
    await _createItemsTable(db);
    for (final row in oldItems) {
      final fileName = row['file_name']! as String;
      final extension = LibraryTypeRules.extensionOfFileName(fileName);
      final bucket = rules.bucketForExtension(extension);
      await db.insert('items', <String, Object?>{
        'id': row['id'],
        'sha256': row['sha256'],
        'bucket': bucket.databaseValue,
        'extension': extension,
        'media_kind': row['media_kind'],
        'file_name': fileName,
        'relative_path': row['relative_path'],
        'mime': row['mime'],
        'size_bytes': row['size_bytes'],
        'width': row['width'],
        'height': row['height'],
        'duration_ms': row['duration_ms'],
        'taken_at': row['taken_at'],
        'imported_at': row['imported_at'],
        'source_path': row['source_path'],
        'source_kind': row['source_kind'],
        'note': row['note'],
        'favorite': row['favorite'],
        'folder_id': row['folder_id'],
      });
    }
    await db.execute('DROP TABLE items_v2');

    // 3. 重建 groups：丢弃系统行（两个内置文件夹 + 两个「日记附件」），
    //    挂在系统文件夹下的用户文件夹提升到根目录，同级重名自动加序号。
    final oldGroups = await db.query(
      'groups',
      orderBy: 'sort_order, created_at',
    );
    final userGroups = [
      for (final row in oldGroups)
        if (row['system_key'] == null) row,
    ];
    final keptIds = <String>{
      for (final row in userGroups) row['id']! as String,
    };
    await db.execute('ALTER TABLE groups RENAME TO groups_v2');
    await _createGroupsTable(db);
    final usedNames = <String, Set<String>>{};
    for (final row in userGroups) {
      final id = row['id']! as String;
      final oldParent = row['parent_id'] as String?;
      final parentId = oldParent != null && keptIds.contains(oldParent)
          ? oldParent
          : null;
      final baseName = row['name']! as String;
      final scope = parentId ?? '';
      final used = usedNames.putIfAbsent(scope, () => <String>{});
      var name = baseName;
      var suffix = 2;
      while (!used.add(name.toLowerCase())) {
        name = '$baseName ($suffix)';
        suffix++;
      }
      await db.insert('groups', <String, Object?>{
        'id': id,
        'name': name,
        'note': row['note'],
        'cover_item_id': row['cover_item_id'],
        'sort_order': row['sort_order'],
        'parent_id': parentId,
        'created_at': row['created_at'],
        'updated_at': row['updated_at'],
      });
    }
    await db.execute('DROP TABLE groups_v2');
    if (hasGroupItems) {
      await db.execute('DROP TABLE group_items');
    }

    await _createIndexes(db);
    await db.insert('library_meta', <String, Object?>{
      'key': 'v3_migrated_at',
      'value': '$now',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await db.insert('library_meta', <String, Object?>{
      'key': 'type_rules_revision',
      'value': '1',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ---------------------------------------------------------------------------
  // v3 → v4
  // ---------------------------------------------------------------------------

  static const List<String> _v3ItemIndexes = <String>[
    'idx_items_imported',
    'idx_items_kind',
    'idx_items_bucket',
    'idx_items_extension',
    'idx_items_source',
    'idx_items_folder',
  ];

  /// v4：引入插件私有沙盒与可见性。
  ///
  /// - 旧的 `plugin:<id>` 来源条目迁为 private，归属该插件；
  /// - 其他来源（file / diary / satellite / 空）保持 shared；
  /// - 去掉 sha256 的全局唯一约束，改为「共享全局唯一 + 私有按插件唯一」。
  static Future<void> _migrateToV4(DatabaseExecutor db) async {
    final oldItems = await db.query('items');
    for (final name in _v3ItemIndexes) {
      await db.execute('DROP INDEX IF EXISTS $name');
    }
    await db.execute('ALTER TABLE items RENAME TO items_v3');
    await _createItemsTable(db);
    for (final row in oldItems) {
      final sourceKind = row['source_kind'] as String? ?? '';
      final isPlugin = sourceKind.startsWith('plugin:');
      final owner = isPlugin
          ? sourceKind.substring('plugin:'.length).trim()
          : '';
      await db.insert('items', <String, Object?>{
        'id': row['id'],
        'sha256': row['sha256'],
        'bucket': row['bucket'],
        'extension': row['extension'],
        'media_kind': row['media_kind'],
        'file_name': row['file_name'],
        'relative_path': row['relative_path'],
        'mime': row['mime'],
        'size_bytes': row['size_bytes'],
        'width': row['width'],
        'height': row['height'],
        'duration_ms': row['duration_ms'],
        'taken_at': row['taken_at'],
        'imported_at': row['imported_at'],
        'source_path': row['source_path'],
        'source_kind': row['source_kind'],
        'note': row['note'],
        'favorite': row['favorite'],
        'folder_id': row['folder_id'],
        'owner_plugin': owner,
        'visibility': isPlugin ? 'private' : 'shared',
      });
    }
    await db.execute('DROP TABLE items_v3');
    await _createIndexes(db);
    await _createVisibilityIndexes(db);
  }

  static Future<bool> _tableExists(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    return rows.isNotEmpty;
  }

  static Future<LibraryTypeRules> _loadRules(DatabaseExecutor db) async {
    final rows = await db.query('type_rules');
    return LibraryTypeRules(<String, LibraryTypeRule>{
      for (final row in rows)
        row['extension']! as String: LibraryTypeRule(
          extension: row['extension']! as String,
          bucket: LibraryBucket.fromDatabase(row['bucket']! as String),
          locked: (row['locked'] as int? ?? 0) != 0,
        ),
    });
  }
}
