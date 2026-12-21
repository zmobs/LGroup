import '../core/app_logger.dart';
import 'diary_meta_database.dart';
import 'diary_repository.dart';
import 'diary_segment_markdown.dart';
import 'diary_topic_repository.dart';
import 'diary_topic_variables.dart';

/// 把"主题 = 全局 Segment"的历史数据迁成"主题 = 数据库记录"。
///
/// 这是 doc/diary-topic-entity.md 的一次性迁移（`topics_as_entities_v1`），
/// 时序上必须在 `topics_to_global_segments_v1` 与 `logs_to_topic_progress_v1`
/// 之后跑：前两者把历史话题折成全局 Segment、把内嵌 logs 拆成独立进展。
///
/// 迁移做三件事：
/// 1. 每个 `global="1"` 碎片 → 一条 `topics` 记录（标题为名），`vars` 拆进
///    `topic_variables`；主题碎片自身降级为普通碎片（清 `global` 与 `vars`），
///    正文原样保留，不搬不删。
/// 2. 所有 `topic="名字"` 的进展 → `topic="tp_xxx"` + `topicName` 快照。
/// 3. 有归属但没有主题碎片的孤儿名字 → 兜底建主题，保住归属关系。
///
/// 用 `app_meta` 一次性标记；中途失败不写标记，下次继续。重跑幂等：
/// 已是指向存在主题的 `tp_` id 直接跳过，只有名字的按名查表。
///
/// **接线时机**：本迁移会把文件里的 `topic` 改写成 id，读端必须能把 id 解析成
/// 名称，所以随读端切换一起启用（见方案 P3），不要单独提前接。
class DiaryTopicEntityMigration {
  DiaryTopicEntityMigration({
    required this.repository,
    required this.metaDatabase,
    required this.topicRepository,
    this.onDayChanged,
  });

  static const String markerKey = 'topics_as_entities_v1';

  final DiaryRepository repository;
  final DiaryMetaDatabase metaDatabase;
  final DiaryTopicRepository topicRepository;

  /// 某天内容被改写后的回调，用于刷新派生索引。
  final Future<void> Function(String dateKey, String content)? onDayChanged;

  /// 最近一次迁移的报告，供 UI / 日志核对。
  DiaryTopicEntityMigrationReport lastReport =
      const DiaryTopicEntityMigrationReport();

  /// 返回本次新建的主题数；已迁移过则返回 0。
  Future<int> run() async {
    if (await metaDatabase.readMeta(markerKey) == '1') {
      lastReport = const DiaryTopicEntityMigrationReport();
      return 0;
    }

    final dates = await repository.entryDates();
    final dayContents = <String, String>{};
    for (final dateKey in dates) {
      dayContents[dateKey] = await repository.contentFor(dateKey);
    }

    var topicsCreated = 0;
    var variablesWritten = 0;
    var unnamedTopics = 0;
    final nameToTopic = <String, DiaryTopic>{};

    // 第一遍：先建立全部主题，第二遍才能把所有名字解析成 id。
    for (final dateKey in dates) {
      for (final block in DiarySegmentMarkdown.splitBlocks(
        dayContents[dateKey]!,
      )) {
        if (block is! DiarySegmentBlock || !block.isGlobal) {
          continue;
        }
        final title = block.title.trim();
        if (title.isEmpty) {
          unnamedTopics++;
          continue;
        }
        final variables = _dedupeVariables(
          TopicVariables.parseDefinitions(block.variables),
        );
        final ensured = await _ensureTopic(
          title,
          variables: variables,
          cache: nameToTopic,
        );
        if (ensured.created) {
          topicsCreated++;
          variablesWritten += variables.length;
        } else if (ensured.variablesApplied) {
          variablesWritten += variables.length;
        }
      }
    }

    var rewritten = 0;
    var demoted = 0;
    var orphanTopics = 0;
    var unresolved = 0;
    final touchedDates = <String>{};

    // 第二遍：重写碎片头部。
    for (final dateKey in dates) {
      final blocks = DiarySegmentMarkdown.splitBlocks(dayContents[dateKey]!);
      var changed = false;

      for (final block in blocks) {
        if (block is! DiarySegmentBlock) {
          continue;
        }
        if (block.isGlobal) {
          // 主题身份已进库，碎片本身只是历史内容，降级为普通碎片。
          if (block.global || block.hasVariables) {
            block.global = false;
            block.variables = '';
            demoted++;
            changed = true;
          }
          continue;
        }
        if (!block.hasTopic) {
          continue;
        }

        final raw = block.topic.trim();
        DiaryTopic? topic;
        if (raw.startsWith(DiaryTopicRepository.idPrefix)) {
          topic = await topicRepository.byId(raw);
          if (topic == null) {
            // 指着一个不存在的主题 id：不猜、不改，留给报告。
            unresolved++;
            continue;
          }
        } else {
          final ensured = await _ensureTopic(raw, cache: nameToTopic);
          topic = ensured.topic;
          if (ensured.created) {
            topicsCreated++;
            orphanTopics++;
          }
        }

        final name = topic.name;
        if (block.topic != topic.id || block.topicName != name) {
          block.topic = topic.id;
          // 快照只是可读性兜底，允许过期；这里顺手写正。
          block.topicName = name;
          rewritten++;
          changed = true;
        }
      }

      if (changed) {
        final updated = DiarySegmentMarkdown.joinBlocks(blocks);
        dayContents[dateKey] = updated;
        await _saveDay(dateKey, updated);
        touchedDates.add(dateKey);
      }
    }

    lastReport = DiaryTopicEntityMigrationReport(
      topicsCreated: topicsCreated,
      variablesWritten: variablesWritten,
      segmentsRewritten: rewritten,
      topicsDemoted: demoted,
      orphanTopics: orphanTopics,
      unnamedTopics: unnamedTopics,
      unresolvedTopics: unresolved,
      dates: touchedDates.toList()..sort(),
    );
    await metaDatabase.writeMeta(markerKey, '1');
    AppLogger.instance.info(
      'Diary',
      '主题实体迁移完成：新建 $topicsCreated 个主题（孤儿 $orphanTopics）、'
          '变量 $variablesWritten 个、重写归属 $rewritten 条、降级主题碎片 $demoted 条',
    );
    return topicsCreated;
  }

  Future<void> _saveDay(String dateKey, String content) async {
    await repository.save(dateKey, content);
    final callback = onDayChanged;
    if (callback != null) {
      await callback(dateKey, content);
    }
  }

  /// 按名称取主题，没有就建；结果写进 [cache]（键为小写名）。
  ///
  /// [variables] 只在"新建"或"已有主题还没有变量"时写入，避免重跑覆盖。
  Future<_EnsuredTopic> _ensureTopic(
    String rawName, {
    List<TopicVariable> variables = const [],
    Map<String, DiaryTopic>? cache,
  }) async {
    final name = rawName.trim();
    final key = name.toLowerCase();
    final cached = cache?[key];
    if (cached != null) {
      // 缓存命中只说明主题记录在，变量可能还是后一天才补上的。
      var variablesApplied = false;
      if (variables.isNotEmpty) {
        final existing = await topicRepository.variablesOf(cached.id);
        if (existing.isEmpty) {
          await topicRepository.setVariables(cached.id, variables);
          variablesApplied = true;
        }
      }
      return _EnsuredTopic(
        cached,
        created: false,
        variablesApplied: variablesApplied,
      );
    }

    var topic = await topicRepository.byName(name);
    var created = false;
    var variablesApplied = false;
    if (topic == null) {
      topic = await topicRepository.create(name: name, variables: variables);
      created = true;
      variablesApplied = variables.isNotEmpty;
    } else if (variables.isNotEmpty) {
      final existing = await topicRepository.variablesOf(topic.id);
      if (existing.isEmpty) {
        await topicRepository.setVariables(topic.id, variables);
        variablesApplied = true;
      }
    }
    cache?[key] = topic;
    return _EnsuredTopic(
      topic,
      created: created,
      variablesApplied: variablesApplied,
    );
  }

  /// `parseDefinitions` 不去重；同名只保留第一个，与"变量名在主题内唯一"一致。
  static List<TopicVariable> _dedupeVariables(List<TopicVariable> parsed) {
    final seen = <String>{};
    return [
      for (final variable in parsed)
        if (seen.add(variable.name)) variable,
    ];
  }
}

class _EnsuredTopic {
  const _EnsuredTopic(
    this.topic, {
    required this.created,
    this.variablesApplied = false,
  });

  final DiaryTopic topic;
  final bool created;
  final bool variablesApplied;
}

/// 一次迁移的报告。
class DiaryTopicEntityMigrationReport {
  const DiaryTopicEntityMigrationReport({
    this.topicsCreated = 0,
    this.variablesWritten = 0,
    this.segmentsRewritten = 0,
    this.topicsDemoted = 0,
    this.orphanTopics = 0,
    this.unnamedTopics = 0,
    this.unresolvedTopics = 0,
    this.dates = const [],
  });

  final int topicsCreated;
  final int variablesWritten;

  /// 归属从名字改成 id 的碎片数。
  final int segmentsRewritten;

  /// 被清掉 `global` / `vars` 的历史主题碎片数。
  final int topicsDemoted;

  /// 没有主题碎片、靠归属兜底建出来的主题数（计入 [topicsCreated]）。
  final int orphanTopics;

  /// 标题为空、无法成为主题的全局碎片数。
  final int unnamedTopics;

  /// 指向不存在的 `tp_` id、未被改动的碎片数。
  final int unresolvedTopics;

  final List<String> dates;

  bool get isEmpty =>
      topicsCreated == 0 &&
      segmentsRewritten == 0 &&
      topicsDemoted == 0 &&
      unnamedTopics == 0 &&
      unresolvedTopics == 0;
}
