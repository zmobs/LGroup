import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import 'diary_topic_variables.dart';

/// 日记元数据（标签、话题、提醒、Segment 索引）共用的 SQLite 连接。
///
/// 文件名沿用 diary_annotations.db，避免已有数据丢失（文本范围标注已移除）。
class DiaryMetaDatabase {
  DiaryMetaDatabase(this._directory);

  /// 元数据库当前 schema 版本。测试用它断言升级结果，避免再加一版迁移时
  /// 满仓库找硬编码数字。
  static const int schemaVersion = 16;

  final Directory _directory;
  Database? _db;

  /// 同一路径的连接按引用计数共享。
  ///
  /// sqflite 默认单实例：同路径返回同一个 [Database]，谁先 `close()` 就会把
  /// 别人的连接一起关掉，之后其它实例的查询只会表现为“读到空/连接已关闭”。
  static final Map<String, Database> _sharedConnections = <String, Database>{};
  static final Map<String, int> _sharedRefCounts = <String, int>{};

  /// 元数据库所在目录。迁移快照等目录级操作需要它。
  Directory get directory => _directory;

  Future<Database> get database async {
    if (_db != null) {
      return _db!;
    }
    await _directory.create(recursive: true);
    final dbPath = p.join(_directory.path, 'diary_annotations.db');
    final shared = _sharedConnections[dbPath];
    if (shared != null) {
      _sharedRefCounts[dbPath] = (_sharedRefCounts[dbPath] ?? 0) + 1;
      _db = shared;
      return shared;
    }
    final opened = await openDatabase(
      dbPath,
      version: schemaVersion,
      onCreate: (db, version) async {
        await _createTagCatalog(db);
        await _createReminders(db);
        await _createAppMeta(db);
        await _createPageModelTables(db);
        await _createDiaryVariablesTables(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await _createTopics(db);
        }
        if (oldVersion < 3) {
          await _createTaggings(db);
        }
        if (oldVersion < 4) {
          await _createReminders(db);
          await _createAppMeta(db);
        }
        if (oldVersion < 5) {
          await _migrateReminderNaming(db);
        }
        if (oldVersion < 6) {
          await _createSegmentIndex(db);
        }
        if (oldVersion < 7) {
          await _dropTextAnnotations(db);
        }
        if (oldVersion < 9) {
          await _dropSegmentContinuesColumn(db);
        }
        if (oldVersion < 10) {
          await _addSegmentGlobalColumn(db);
        }
        if (oldVersion < 11) {
          await _createSegmentDeltas(db);
        }
        if (oldVersion < 12) {
          await _createTopicEntity(db);
        }
        if (oldVersion < 13) {
          await _createVariableLedger(db);
        }
        if (oldVersion < 14) {
          await _createTopicRecords(db);
        }
        if (oldVersion < 15) {
          await _addReminderPageIdColumn(db);
        }
        if (oldVersion < 16) {
          await _migrateToDiaryVariables(db);
        }
      },
    );
    _sharedConnections[dbPath] = opened;
    _sharedRefCounts[dbPath] = (_sharedRefCounts[dbPath] ?? 0) + 1;
    _db = opened;
    return opened;
  }

  Future<void> close() async {
    final db = _db;
    if (db == null) {
      return;
    }
    _db = null;
    final path = db.path;
    final remaining = (_sharedRefCounts[path] ?? 1) - 1;
    if (remaining <= 0) {
      _sharedRefCounts.remove(path);
      _sharedConnections.remove(path);
      await db.close();
      return;
    }
    _sharedRefCounts[path] = remaining;
  }

  /// 读取一次性迁移标记等键值（`app_meta` 表）。
  Future<String?> readMeta(String key) async {
    final db = await database;
    final rows = await db.query(
      'app_meta',
      where: 'key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return rows.first['value'] as String?;
  }

  /// 写入一次性迁移标记；重复写入会覆盖。数据库不可写时调用方自行忽略。
  Future<void> writeMeta(String key, String value) async {
    final db = await database;
    await db.insert('app_meta', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<void> _createTagCatalog(Database db) async {
    await db.execute('''
      CREATE TABLE tag_catalog (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        color INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  /// 话题目录（话题名去重、大小写不敏感）。
  static Future<void> _createTopics(Database db) async {
    await db.execute('''
      CREATE TABLE topics (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
  }

  /// 多态标签关联：一个标签可打在片段、话题或提醒上。
  static Future<void> _createTaggings(Database db) async {
    await db.execute('''
      CREATE TABLE taggings (
        tag_id TEXT NOT NULL,
        target_type TEXT NOT NULL,
        target_id TEXT NOT NULL,
        date_key TEXT,
        PRIMARY KEY (tag_id, target_type, target_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_taggings_target ON taggings(target_type, target_id)',
    );
    await db.execute('CREATE INDEX idx_taggings_tag ON taggings(tag_id)');
    await db.execute('CREATE INDEX idx_taggings_date ON taggings(date_key)');
  }

  /// 提醒的唯一数据源。提醒是独立功能，不属于 Segment，也不占用"待办"这个名字。
  static Future<void> _createReminders(Database db) async {
    await db.execute('''
      CREATE TABLE reminders (
        id TEXT PRIMARY KEY,
        scheduled_at INTEGER NOT NULL,
        message TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',
        remind_daily INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        completed_at INTEGER,
        notified_at INTEGER,
        page_id TEXT NOT NULL DEFAULT ''
      )
    ''');
    await db.execute(
      'CREATE INDEX idx_reminders_scheduled ON reminders(scheduled_at)',
    );
    await db.execute('CREATE INDEX idx_reminders_status ON reminders(status)');
  }

  /// Segment 派生索引。Markdown 是唯一真相，这张表随时可清空重建。
  static Future<void> _createSegmentIndex(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS segment_index (
        date_key TEXT NOT NULL,
        file_name TEXT NOT NULL,
        segment_id TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT '',
        topic TEXT NOT NULL DEFAULT '',
        is_global INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (date_key, file_name)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS segment_tags (
        date_key TEXT NOT NULL,
        file_name TEXT NOT NULL,
        tag TEXT NOT NULL,
        PRIMARY KEY (date_key, file_name, tag)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_index_topic '
      'ON segment_index(topic)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_index_global '
      'ON segment_index(is_global)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_tags_tag ON segment_tags(tag)',
    );
  }

  /// v11：主题变量增量的派生表。一条进展对每个变量一行，值为缩放后的整数。
  ///
  /// 与 segment_index 一样是纯缓存：Markdown 文件里的 `deltas` 才是真相，
  /// 这张表清空后可随索引一起重建。按 (date_key, file_name) 与索引同生命周期。
  static Future<void> _createSegmentDeltas(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS segment_deltas (
        date_key TEXT NOT NULL,
        file_name TEXT NOT NULL,
        var_name TEXT NOT NULL,
        value INTEGER NOT NULL,
        PRIMARY KEY (date_key, file_name, var_name)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_deltas_var '
      'ON segment_deltas(var_name)',
    );
    AppLogger.instance.info('Diary', 'v11 迁移：新增 segment_deltas 派生表');
  }

  /// v12：主题回归数据库实体（见 doc/diary-topic-entity.md）。
  ///
  /// 主题只是一条记录：名称、说明、变量定义都在库里，碎片用稳定的
  /// `topic_id` 归属。全部是加法，旧库缺表时逐项补齐：
  ///
  /// - `topics` 补 `description` / `archived_at`（软删）；
  /// - 新增 `topic_variables`（一个主题多条变量定义）；
  /// - `segment_index` 补 `topic_id`，旧的 `topic` 列改作名称快照。
  ///
  /// 主题与提醒一样是"元数据只在 DB"的类别，不属于可丢弃的派生索引：
  /// `DiarySegmentIndexRepository.clear()` 不得清空这两张表。
  static Future<void> _createTopicEntity(Database db) async {
    if (!await _tableExists(db, 'topics')) {
      await _createTopics(db);
    }
    final topicColumns = await db.rawQuery('PRAGMA table_info(topics)');
    final topicColumnNames = {
      for (final row in topicColumns) row['name'] as String?,
    };
    if (!topicColumnNames.contains('description')) {
      await db.execute(
        "ALTER TABLE topics ADD COLUMN description TEXT NOT NULL DEFAULT ''",
      );
    }
    if (!topicColumnNames.contains('archived_at')) {
      await db.execute('ALTER TABLE topics ADD COLUMN archived_at INTEGER');
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS topic_variables (
        topic_id TEXT NOT NULL,
        variable_id TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL,
        unit TEXT NOT NULL DEFAULT '',
        scale INTEGER NOT NULL DEFAULT 0,
        position INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (topic_id, name)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_topic_variables_topic '
      'ON topic_variables(topic_id)',
    );
    if (await _tableExists(db, 'segment_index')) {
      final segmentColumns = await db.rawQuery(
        'PRAGMA table_info(segment_index)',
      );
      if (!segmentColumns.any((row) => row['name'] == 'topic_id')) {
        await db.execute(
          "ALTER TABLE segment_index ADD COLUMN topic_id TEXT NOT NULL DEFAULT ''",
        );
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_segment_index_topic_id '
        'ON segment_index(topic_id)',
      );
    }
    AppLogger.instance.info(
      'Diary',
      'v12 迁移：主题实体（topics 补列 + topic_variables + segment_index.topic_id）',
    );
  }

  /// v13：变量稳定 id + 变更流水表（只追加的审计日志）。
  ///
  /// 流水不是真相：碎片 Markdown 头部的 `deltas` 才是；当前值仍由 deltas 求和。
  /// 它和 [topics] 一样属于元数据，清派生索引时不能清这张表。
  static Future<void> _createVariableLedger(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(topic_variables)');
    if (!columns.any((row) => row['name'] == 'variable_id')) {
      await db.execute(
        "ALTER TABLE topic_variables ADD COLUMN variable_id TEXT NOT NULL DEFAULT ''",
      );
    }
    final rows = await db.query(
      'topic_variables',
      columns: ['topic_id', 'name', 'variable_id'],
    );
    for (final row in rows) {
      if ((row['variable_id'] as String?)?.isNotEmpty ?? false) {
        continue;
      }
      // 按 (topic_id, name) 生成，重跑迁移不会换号；改名不改变它。
      await db.update(
        'topic_variables',
        {
          'variable_id':
              '${TopicVariables.variableIdPrefix}${row['topic_id']}_${row['name']}',
        },
        where: 'topic_id = ? AND name = ?',
        whereArgs: [row['topic_id'], row['name']],
      );
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS topic_variable_changes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        topic_id TEXT NOT NULL,
        variable_id TEXT NOT NULL DEFAULT '',
        variable_name TEXT NOT NULL,
        fragment_id TEXT NOT NULL,
        fragment_title TEXT NOT NULL DEFAULT '',
        date_key TEXT NOT NULL,
        old_value INTEGER,
        new_value INTEGER,
        scale INTEGER NOT NULL DEFAULT 0,
        kind TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_variable_changes_topic_time '
      'ON topic_variable_changes(topic_id, created_at DESC, id DESC)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_variable_changes_variable '
      'ON topic_variable_changes(topic_id, variable_id, created_at DESC, id DESC)',
    );
    AppLogger.instance.info('Diary', 'v13 迁移：变量稳定 id 与变更流水表');
  }

  /// 页索引与页标签两张派生表（可随时清空重建）。
  static Future<void> _createPageModelTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS page_index (
        date_key TEXT NOT NULL,
        page_id TEXT NOT NULL,
        file_name TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT '',
        created_at INTEGER,
        updated_at INTEGER,
        mtime INTEGER,
        size INTEGER,
        PRIMARY KEY (date_key, page_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_page_index_date ON page_index(date_key)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS page_tags (
        date_key TEXT NOT NULL,
        page_id TEXT NOT NULL,
        tag TEXT NOT NULL,
        PRIMARY KEY (date_key, page_id, tag)
      )
    ''');
  }

  /// v16：主题简化为「日记变量」——全局变量 + 增量记录，旧主题数据直接舍弃。
  static Future<void> _migrateToDiaryVariables(Database db) async {
    await db.execute('DROP TABLE IF EXISTS topics');
    await db.execute('DROP TABLE IF EXISTS topic_variables');
    await db.execute('DROP TABLE IF EXISTS topic_records');
    await db.execute('DROP TABLE IF EXISTS topic_record_values');
    await db.execute('DROP TABLE IF EXISTS topic_variable_changes');
    await db.execute('DROP TABLE IF EXISTS taggings');
    await db.execute('DROP TABLE IF EXISTS segment_index');
    await db.execute('DROP TABLE IF EXISTS segment_tags');
    await db.execute('DROP TABLE IF EXISTS segment_deltas');
    await _createPageModelTables(db);
    await _createDiaryVariablesTables(db);
    AppLogger.instance.info('Diary', 'v16 迁移：主题改为日记变量');
  }

  static Future<void> _createDiaryVariablesTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS diary_variables (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL UNIQUE COLLATE NOCASE,
        unit TEXT NOT NULL DEFAULT '',
        scale INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS diary_variable_records (
        id TEXT PRIMARY KEY,
        variable_id TEXT NOT NULL,
        date_key TEXT NOT NULL,
        delta_micros INTEGER NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_variable_records_var_date '
      'ON diary_variable_records(variable_id, date_key, created_at)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_variable_records_date '
      'ON diary_variable_records(date_key)',
    );
  }

  /// v14：页模型落库 + 主题记录独立成表。
  ///
  /// - 新增 `page_index` / `page_tags`（纯派生，可随时重建）；
  /// - 新增 `topic_records` / `topic_record_values`（主题记录的唯一真相）；
  /// - 删除 `taggings`、`segment_index`、`segment_tags`、`segment_deltas`、
  ///   `topic_variable_changes`：它们都建立在"标签多目标 / 进展寄生在碎片上"上。
  static Future<void> _createTopicRecords(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS page_index (
        date_key TEXT NOT NULL,
        page_id TEXT NOT NULL,
        file_name TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT '',
        created_at INTEGER,
        updated_at INTEGER,
        mtime INTEGER,
        size INTEGER,
        PRIMARY KEY (date_key, page_id)
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_page_index_date ON page_index(date_key)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS page_tags (
        date_key TEXT NOT NULL,
        page_id TEXT NOT NULL,
        tag TEXT NOT NULL,
        PRIMARY KEY (date_key, page_id, tag)
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS topic_records (
        id TEXT PRIMARY KEY,
        topic_id TEXT NOT NULL,
        date_key TEXT NOT NULL,
        note TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_topic_records_topic '
      'ON topic_records(topic_id, date_key)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS topic_record_values (
        record_id TEXT NOT NULL,
        variable_id TEXT NOT NULL,
        value INTEGER NOT NULL,
        PRIMARY KEY (record_id, variable_id)
      )
    ''');
    await db.execute('DROP TABLE IF EXISTS taggings');
    await db.execute('DROP TABLE IF EXISTS segment_index');
    await db.execute('DROP TABLE IF EXISTS segment_tags');
    await db.execute('DROP TABLE IF EXISTS segment_deltas');
    await db.execute('DROP TABLE IF EXISTS topic_variable_changes');
    AppLogger.instance.info('Diary', 'v14 迁移：页模型与主题记录');
  }

  /// v10：给 Segment 索引加全局标记列；索引可从文件重建，旧行一律视为本地。
  static Future<void> _addSegmentGlobalColumn(Database db) async {
    if (!await _tableExists(db, 'segment_index')) {
      return;
    }
    final rows = await db.rawQuery('PRAGMA table_info(segment_index)');
    if (rows.any((row) => row['name'] == 'is_global')) {
      return;
    }
    await db.execute(
      'ALTER TABLE segment_index '
      'ADD COLUMN is_global INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_index_global '
      'ON segment_index(is_global)',
    );
    AppLogger.instance.info('Diary', 'v10 迁移：Segment 索引新增 is_global 列');
  }

  /// v9：移除 Segment 索引的 continues 列。
  ///
  /// 延续链已下线，Segment 永不跨日期；跨日期视图只靠话题名聚合。SQLite 老版本
  /// 不支持 DROP COLUMN，这里重建表，只保留与文件真相一致的字段。
  static Future<void> _dropSegmentContinuesColumn(Database db) async {
    if (!await _tableExists(db, 'segment_index')) {
      return;
    }
    final rows = await db.rawQuery('PRAGMA table_info(segment_index)');
    final hasColumn = rows.any((row) => row['name'] == 'continues');
    if (!hasColumn) {
      return;
    }
    await db.execute('DROP INDEX IF EXISTS idx_segment_index_continues');
    await db.execute('DROP TABLE IF EXISTS segment_index_v9');
    await db.execute('''
      CREATE TABLE segment_index_v9 (
        date_key TEXT NOT NULL,
        file_name TEXT NOT NULL,
        segment_id TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT '',
        topic TEXT NOT NULL DEFAULT '',
        created_at INTEGER,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (date_key, file_name)
      )
    ''');
    await db.execute('''
      INSERT INTO segment_index_v9
        (date_key, file_name, segment_id, title, status, topic, created_at, updated_at)
      SELECT date_key, file_name, segment_id, title, status, topic, created_at, updated_at
      FROM segment_index
    ''');
    await db.execute('DROP TABLE segment_index');
    await db.execute('ALTER TABLE segment_index_v9 RENAME TO segment_index');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_segment_index_topic '
      'ON segment_index(topic)',
    );
    AppLogger.instance.info('Diary', 'v9 迁移：移除 Segment 索引的 continues 列');
  }

  /// 记录一次性迁移标记等键值，避免重复导入。
  static Future<void> _createAppMeta(Database db) async {
    await db.execute('''
      CREATE TABLE app_meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  /// v7：移除文本范围标注。
  ///
  /// 标签只能打在 Segment / 话题 / 提醒上。旧库里的 `annotations`、
  /// `annotation_tags` 与 `text_range` 关联都属于已下线的功能，一并清掉；
  /// 标签目录本身保留，Segment / 话题 / 提醒的关联不受影响。
  static Future<void> _dropTextAnnotations(Database db) async {
    var removedTaggings = 0;
    if (await _tableExists(db, 'taggings')) {
      removedTaggings = await db.delete(
        'taggings',
        where: 'target_type = ?',
        whereArgs: ['text_range'],
      );
    }
    await db.execute('DROP TABLE IF EXISTS annotation_tags');
    await db.execute('DROP TABLE IF EXISTS annotations');
    AppLogger.instance.info(
      'Diary',
      'v7 迁移：移除文本范围标注（清理 text_range 关联 $removedTaggings 条）',
    );
  }

  /// v5：把"待办"这个名字从提醒上摘掉，避免和 Segment 的状态混淆。
  ///
  /// - `taggings.target_type` 里的 `todo` 存的是提醒 id，改名为 `reminder`；
  /// - `reminders.status` 的 `todo` 改为 `pending`，语义不变。
  ///
  /// 旧库可能只建了一部分表，缺表时跳过而不是让升级失败。
  static Future<void> _migrateReminderNaming(Database db) async {
    if (await _tableExists(db, 'taggings')) {
      await db.rawUpdate(
        "UPDATE OR IGNORE taggings SET target_type = 'reminder' "
        "WHERE target_type = 'todo'",
      );
    }
    if (await _tableExists(db, 'reminders')) {
      await db.rawUpdate(
        "UPDATE reminders SET status = 'pending' WHERE status = 'todo'",
      );
    }
  }

  /// v15：提醒绑定日记页（`page_id`，空串表示不绑定）。
  static Future<void> _addReminderPageIdColumn(Database db) async {
    if (!await _tableExists(db, 'reminders')) {
      return;
    }
    final columns = await db.rawQuery('PRAGMA table_info(reminders)');
    final hasPageId = columns.any((row) => row['name'] == 'page_id');
    if (hasPageId) {
      return;
    }
    await db.execute(
      "ALTER TABLE reminders ADD COLUMN page_id TEXT NOT NULL DEFAULT ''",
    );
  }

  static Future<bool> _tableExists(Database db, String name) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
      [name],
    );
    return rows.isNotEmpty;
  }
}
