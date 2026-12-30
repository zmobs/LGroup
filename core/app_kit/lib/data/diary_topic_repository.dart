import 'dart:math';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import 'diary_meta_database.dart';
import 'diary_topic_variables.dart';

/// 主题（Topic）记录。
///
/// 主题是纯元数据，不再是"带 `global="1"` 的碎片"：它没有自己的碎片文件，
/// 名称与变量定义只存在 `diary_annotations.db` 里，碎片用稳定的
/// `topic="tp_xxx"` 归属（见 doc/diary-topic-entity.md）。
class DiaryTopic {
  const DiaryTopic({
    required this.id,
    required this.name,
    required this.description,
    required this.createdAt,
    required this.updatedAt,
    this.archivedAt,
  });

  final String id;
  final String name;

  /// 主题说明，纯文本；不承载 Markdown 结构，也没有附件。
  final String description;

  final DateTime createdAt;
  final DateTime updatedAt;

  /// 归档时间；不为空表示已软删，碎片与归属仍然保留。
  final DateTime? archivedAt;

  bool get isArchived => archivedAt != null;

  DiaryTopic copyWith({
    String? name,
    String? description,
    DateTime? updatedAt,
    DateTime? archivedAt,
    bool clearArchivedAt = false,
  }) {
    return DiaryTopic(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      archivedAt: clearArchivedAt ? null : (archivedAt ?? this.archivedAt),
    );
  }

  factory DiaryTopic.fromMap(Map<String, Object?> map) {
    return DiaryTopic(
      id: map['id'] as String,
      name: map['name'] as String,
      description: (map['description'] as String?) ?? '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(map['updated_at'] as int),
      archivedAt: map['archived_at'] is int
          ? DateTime.fromMillisecondsSinceEpoch(map['archived_at'] as int)
          : null,
    );
  }
}

/// 主题表的唯一入口：增删改查、变量定义、归档/恢复。
///
/// 名称是主题的显示身份，大小写不敏感唯一；碎片从不存名称作为键，
/// 所以 [rename] 不需要扫描任何文件。
class DiaryTopicRepository {
  DiaryTopicRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;
  final Random _random = Random.secure();

  /// 主题 id 前缀。碎片 `topic` 以此开头即视为稳定的主题 id，而不是旧式名字。
  static const String idPrefix = 'tp_';

  Future<Database> get database => _metaDb.database;

  /// 在用主题，按名称排序；[includeArchived] 为 true 时连归档一起返回。
  Future<List<DiaryTopic>> list({bool includeArchived = false}) async {
    final db = await database;
    final rows = await db.query(
      'topics',
      where: includeArchived ? null : 'archived_at IS NULL',
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return rows.map(DiaryTopic.fromMap).toList();
  }

  Future<DiaryTopic?> byId(String id) async {
    final db = await database;
    final rows = await db.query(
      'topics',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : DiaryTopic.fromMap(rows.first);
  }

  /// 按名称查主题（大小写不敏感）。供"只有名字、没有 id"的旧文件降级解析。
  Future<DiaryTopic?> byName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final db = await database;
    final rows = await db.query(
      'topics',
      where: 'name = ? COLLATE NOCASE',
      whereArgs: [trimmed],
      limit: 1,
    );
    return rows.isEmpty ? null : DiaryTopic.fromMap(rows.first);
  }

  /// 新建主题。名称去空白后不能为空，且不能与已有主题重名（忽略大小写）。
  ///
  /// [variables] 一并写入；校验失败时不留下半条记录（单事务）。
  Future<DiaryTopic> create({
    required String name,
    String description = '',
    List<TopicVariable> variables = const [],
  }) async {
    final trimmed = _validName(name);
    _validateVariables(variables);
    final db = await database;
    final now = DateTime.now();
    final topic = DiaryTopic(
      id: _newId(idPrefix),
      name: trimmed,
      description: description,
      createdAt: now,
      updatedAt: now,
    );
    try {
      await db.transaction((txn) async {
        await txn.insert('topics', {
          'id': topic.id,
          'name': topic.name,
          'description': topic.description,
          'created_at': now.millisecondsSinceEpoch,
          'updated_at': now.millisecondsSinceEpoch,
        });
        await _replaceVariables(txn, topic.id, variables);
      });
    } on DatabaseException catch (error, stackTrace) {
      if (error.isUniqueConstraintError()) {
        AppLogger.instance.warn(
          'DiaryTopicRepository',
          '创建主题失败，主题名已存在：$name',
          error: error,
          stackTrace: stackTrace,
        );
        throw ArgumentError.value(name, 'name', '主题名已存在');
      }
      AppLogger.instance.error(
        'DiaryTopicRepository',
        '创建主题失败：$name',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
    return topic;
  }

  /// 改名。只动这一条记录，不触碰任何碎片文件。
  Future<void> rename(String id, String newName) async {
    final trimmed = _validName(newName);
    final current = await byId(id);
    if (current == null) {
      throw ArgumentError.value(id, 'id', '主题不存在');
    }
    if (current.name == trimmed) {
      return;
    }
    final db = await database;
    try {
      await db.update(
        'topics',
        {'name': trimmed, 'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [id],
      );
    } on DatabaseException catch (error, stackTrace) {
      if (error.isUniqueConstraintError()) {
        AppLogger.instance.warn(
          'DiaryTopicRepository',
          '重命名主题失败，主题名已存在：$newName',
          error: error,
          stackTrace: stackTrace,
        );
        throw ArgumentError.value(newName, 'newName', '主题名已存在');
      }
      AppLogger.instance.error(
        'DiaryTopicRepository',
        '重命名主题失败：$id',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<void> updateDescription(String id, String description) async {
    final db = await database;
    await db.update(
      'topics',
      {
        'description': description,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// 主题的变量定义，按写入顺序返回。
  Future<List<TopicVariable>> variablesOf(String topicId) async {
    final db = await database;
    final rows = await db.query(
      'topic_variables',
      where: 'topic_id = ?',
      whereArgs: [topicId],
      orderBy: 'position ASC, name COLLATE NOCASE ASC',
    );
    return [
      for (final row in rows)
        TopicVariable(
          id: (row['variable_id'] as String?) ?? '',
          name: row['name'] as String,
          unit: (row['unit'] as String?) ?? '',
          scale: (row['scale'] as int?) ?? 0,
        ),
    ];
  }

  /// 整体替换变量定义（单事务）。变量名在主题内唯一。
  ///
  /// 带稳定 id 的既有变量保留原 id——改名只改名字，流水按 id 关联不会断；
  /// 新变量分配新 id，本次没带回来的 id 视为删除。
  Future<void> setVariables(
    String topicId,
    List<TopicVariable> variables,
  ) async {
    _validateVariables(variables);
    final db = await database;
    await db.transaction((txn) async {
      await _replaceVariables(txn, topicId, variables);
      await txn.update(
        'topics',
        {'updated_at': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [topicId],
      );
    });
  }

  /// 归档（软删）：碎片与归属全部保留，可 [restore]。
  Future<void> archive(String id) async {
    final db = await database;
    await db.update(
      'topics',
      {
        'archived_at': DateTime.now().millisecondsSinceEpoch,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> restore(String id) async {
    final db = await database;
    await db.update(
      'topics',
      {
        'archived_at': null,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// 硬删主题记录、变量定义与全部记录。调用方先做二次确认。
  Future<void> delete(String id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete(
        'topic_record_values',
        where: 'record_id IN (SELECT id FROM topic_records WHERE topic_id = ?)',
        whereArgs: [id],
      );
      await txn.delete('topic_records', where: 'topic_id = ?', whereArgs: [id]);
      await txn.delete(
        'topic_variables',
        where: 'topic_id = ?',
        whereArgs: [id],
      );
      await txn.delete('topics', where: 'id = ?', whereArgs: [id]);
    });
  }

  String _validName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(name, 'name', '主题名不能为空');
    }
    return trimmed;
  }

  void _validateVariables(List<TopicVariable> variables) {
    if (variables.length > TopicVariables.maxVariables) {
      throw ArgumentError.value(
        variables.length,
        'variables',
        '变量最多 ${TopicVariables.maxVariables} 个',
      );
    }
    final seen = <String>{};
    for (final variable in variables) {
      if (!variable.isValid) {
        throw ArgumentError.value(
          variable.name,
          'variables',
          '变量定义不合法：名称不能为空且不能含冒号或逗号，小数位 0..'
              '${TopicVariables.maxScale}',
        );
      }
      if (!seen.add(variable.name)) {
        throw ArgumentError.value(variable.name, 'variables', '变量名重复');
      }
    }
  }

  Future<void> _replaceVariables(
    DatabaseExecutor exec,
    String topicId,
    List<TopicVariable> variables,
  ) async {
    final rows = await exec.query(
      'topic_variables',
      columns: ['variable_id', 'name'],
      where: 'topic_id = ?',
      whereArgs: [topicId],
    );
    final existingIds = <String>{};
    final idByName = <String, String>{};
    for (final row in rows) {
      final id = (row['variable_id'] as String?) ?? '';
      if (id.isNotEmpty) {
        existingIds.add(id);
      }
      idByName[row['name'] as String] = id;
    }

    final keptIds = <String>[];
    final resolved = <({String id, TopicVariable variable, int position})>[];
    for (var i = 0; i < variables.length; i++) {
      final variable = variables[i];
      var id = variable.id.trim();
      if (id.isEmpty || !existingIds.contains(id)) {
        final legacyId = idByName[variable.name] ?? '';
        if (legacyId.isNotEmpty && !keptIds.contains(legacyId)) {
          id = legacyId;
        } else {
          id = TopicVariables.newVariableId();
        }
      }
      keptIds.add(id);
      resolved.add((id: id, variable: variable, position: i));
    }

    // 整体替换：先删光再插入，改名（A→B）不会留下旧名字的行。
    // 主键是 (topic_id, name)，只按 variable_id 保留旧行挡不住改名后的新增行。
    await exec.delete(
      'topic_variables',
      where: 'topic_id = ?',
      whereArgs: [topicId],
    );
    for (final item in resolved) {
      await exec.insert('topic_variables', {
        'topic_id': topicId,
        'variable_id': item.id,
        'name': item.variable.name.trim(),
        'unit': item.variable.unit.trim(),
        'scale': item.variable.scale,
        'position': item.position,
      });
    }
  }

  String _newId(String prefix) {
    final buffer = StringBuffer(prefix);
    for (var i = 0; i < 8; i++) {
      buffer.write(_random.nextInt(16).toRadixString(16));
    }
    return buffer.toString();
  }
}
