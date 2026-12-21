import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'diary_meta_database.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_topic_repository.dart';
import 'diary_topic_variables.dart';

/// 一条主题变量变更（审计日志，只追加）。
///
/// 值统一用固定精度 micros（×10^4），展示时再按 [scale] 格式化。
/// [variableId] 是变量的稳定 id；[variableName] 只是本次变更时的名字快照，
/// 改名不会改写历史行。
class DiaryVariableChange {
  const DiaryVariableChange({
    required this.id,
    required this.topicId,
    required this.variableId,
    required this.variableName,
    required this.fragmentId,
    required this.fragmentTitle,
    required this.dateKey,
    this.oldValue,
    required this.newValue,
    required this.scale,
    required this.kind,
    required this.createdAt,
  });

  factory DiaryVariableChange.fromMap(Map<String, Object?> map) {
    return DiaryVariableChange(
      id: map['id'] as int,
      topicId: map['topic_id'] as String,
      variableId: (map['variable_id'] as String?) ?? '',
      variableName: map['variable_name'] as String,
      fragmentId: map['fragment_id'] as String,
      fragmentTitle: (map['fragment_title'] as String?) ?? '',
      dateKey: map['date_key'] as String,
      oldValue: map['old_value'] as int?,
      newValue: map['new_value'] as int?,
      scale: (map['scale'] as int?) ?? 0,
      kind: map['kind'] as String,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
    );
  }

  final int id;
  final String topicId;
  final String variableId;
  final String variableName;
  final String fragmentId;
  final String fragmentTitle;
  final String dateKey;
  final int? oldValue;
  final int? newValue;
  final int scale;
  final String kind;
  final DateTime createdAt;

  bool get isAdd => kind == 'add';
  bool get isRemove => kind == 'remove';

  /// 这次变更相对上一条的带符号差值（micros）。
  int get signedDelta => (newValue ?? 0) - (oldValue ?? 0);

  /// 把某个值按本条记录的精度格式化，避免以后改小数位导致历史显示错位。
  String format(int? value, {String unit = ''}) {
    if (value == null) {
      return '—';
    }
    return TopicVariables.formatMicros(value, scale, unit: unit);
  }
}

/// 主题变量变更流水的唯一入口。
///
/// 这是**审计日志**，不是真相：碎片 Markdown 的 `deltas` 才是；当前值仍由
/// deltas 求和得出。因此写入失败只记日志，不回滚文件；`clearDerivedIndex`
/// 也不会清这张表。
class DiaryVariableChangeRepository {
  DiaryVariableChangeRepository(this._metaDb);

  final DiaryMetaDatabase _metaDb;

  Future<Database> get _database => _metaDb.database;

  /// 对比一条碎片保存前后的 `deltas`，每个变化的变量追加一行流水。
  ///
  /// [variables] 必须是该主题当前的变量定义（含稳定 id）；未定义变量只保留
  /// 原文、不写流水，与汇总端忽略未定义变量的口径一致。
  Future<int> recordDiff({
    required String topicId,
    required List<TopicVariable> variables,
    required String fragmentId,
    required String fragmentTitle,
    required String dateKey,
    required String oldDeltas,
    required String newDeltas,
    DateTime? at,
  }) async {
    final byName = {for (final variable in variables) variable.name: variable};
    final previous = parseMicros(oldDeltas);
    final current = parseMicros(newDeltas);
    final names = {...previous.keys, ...current.keys};
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    final db = await _database;
    var written = 0;
    await db.transaction((txn) async {
      for (final name in names) {
        final variable = byName[name];
        if (variable == null) {
          continue;
        }
        final oldValue = previous[name];
        final newValue = current[name];
        if (oldValue == newValue) {
          continue;
        }
        final kind = oldValue == null
            ? 'add'
            : (newValue == null ? 'remove' : 'edit');
        await txn.insert('topic_variable_changes', {
          'topic_id': topicId,
          'variable_id': variable.id,
          'variable_name': name,
          'fragment_id': fragmentId,
          'fragment_title': fragmentTitle,
          'date_key': dateKey,
          'old_value': oldValue,
          'new_value': newValue,
          'scale': variable.scale,
          'kind': kind,
          'created_at': now,
        });
        written++;
      }
    });
    return written;
  }

  /// 一次写入一条完整的初始流水，供历史回填使用（幂等由调用方的标记保证）。
  Future<void> addBackfillRow({
    required String topicId,
    required TopicVariable variable,
    required String fragmentId,
    required String fragmentTitle,
    required String dateKey,
    required int value,
    required DateTime at,
  }) async {
    final db = await _database;
    await db.insert('topic_variable_changes', {
      'topic_id': topicId,
      'variable_id': variable.id,
      'variable_name': variable.name,
      'fragment_id': fragmentId,
      'fragment_title': fragmentTitle,
      'date_key': dateKey,
      'old_value': null,
      'new_value': value,
      'scale': variable.scale,
      'kind': 'add',
      'created_at': at.millisecondsSinceEpoch,
    });
  }

  /// 按时间倒序取某个主题的流水；[variableId] 可按稳定 id 过滤（改名不断）。
  Future<List<DiaryVariableChange>> listForTopic(
    String topicId, {
    String? variableId,
    int limit = 300,
  }) async {
    final db = await _database;
    final filter = variableId == null
        ? 'topic_id = ?'
        : 'topic_id = ? AND variable_id = ?';
    final args = variableId == null ? [topicId] : [topicId, variableId];
    final rows = await db.query(
      'topic_variable_changes',
      where: filter,
      whereArgs: args,
      orderBy: 'created_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(DiaryVariableChange.fromMap).toList();
  }

  /// 解析 `deltas` 原文为 `变量名 → micros`。非法项跳过，与汇总端一致。
  static Map<String, int> parseMicros(String raw) {
    final result = <String, int>{};
    for (final part in raw.split(',')) {
      final pieces = part.split(':');
      if (pieces.length != 2) {
        continue;
      }
      final name = pieces[0].trim();
      final value = TopicVariables.parseToMicros(pieces[1]);
      if (name.isEmpty || value == null) {
        continue;
      }
      result[name] = value;
    }
    return result;
  }

  /// 历史回填：给升级前已有的 deltas 各播一条 `add`。
  ///
  /// 时间取碎片的创建时间（无则取当前时间），只记录当前仍归属已知主题的碎片。
  /// 调用方用 `app_meta` 标记保证只跑一次。
  Future<int> backfillFromFragments({
    required DiaryRepository diaryRepository,
    required DiaryTopicRepository topicRepository,
  }) async {
    final topics = await topicRepository.list(includeArchived: true);
    final ids = {for (final topic in topics) topic.id};
    final idByName = {
      for (final topic in topics) topic.name.toLowerCase(): topic.id,
    };
    final variablesByTopic = <String, List<TopicVariable>>{};
    var written = 0;

    for (final dateKey in await diaryRepository.entryDates()) {
      final blocks = DiarySegmentMarkdown.splitBlocks(
        await diaryRepository.contentFor(dateKey),
      );
      for (final block in blocks) {
        if (block is! DiarySegmentBlock || block.deltas.trim().isEmpty) {
          continue;
        }
        final rawTopic = block.topic.trim();
        String? topicId;
        if (ids.contains(rawTopic)) {
          topicId = rawTopic;
        } else if (!rawTopic.startsWith(DiaryTopicRepository.idPrefix)) {
          topicId = idByName[rawTopic.toLowerCase()];
        }
        if (topicId == null) {
          continue;
        }
        if (!variablesByTopic.containsKey(topicId)) {
          variablesByTopic[topicId] = await topicRepository.variablesOf(
            topicId,
          );
        }
        final byName = {
          for (final variable in variablesByTopic[topicId]!)
            variable.name: variable,
        };
        final at = DateTime.tryParse(block.created) ?? DateTime.now();
        for (final entry in parseMicros(block.deltas).entries) {
          final variable = byName[entry.key];
          if (variable == null) {
            continue;
          }
          await addBackfillRow(
            topicId: topicId,
            variable: variable,
            fragmentId: block.id,
            fragmentTitle: block.title,
            dateKey: dateKey,
            value: entry.value,
            at: at,
          );
          written++;
        }
      }
    }
    return written;
  }
}
