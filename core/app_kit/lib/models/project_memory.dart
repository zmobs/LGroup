/// 工程记忆：一条可被注入 system prompt、也可在界面上查看/删除的事实。
///
/// 与 bot 的长期记忆（`agent_memory_store.dart`）分开：这里按工程隔离，
/// 条目带 `updatedAt` / `deviceId`，用于多设备条目级 LWW 合并。
library;

enum ProjectMemoryKind {
  preference('preference', '偏好'),
  step('step', '步骤'),
  fact('fact', '结论');

  const ProjectMemoryKind(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static ProjectMemoryKind parse(Object? raw) {
    final value = raw is String ? raw.trim() : '';
    for (final kind in values) {
      if (kind.storageKey == value) {
        return kind;
      }
    }
    return ProjectMemoryKind.fact;
  }
}

enum ProjectMemorySource {
  explicit('explicit', '手动'),
  derived('derived', '规则'),
  llm('llm', '模型');

  const ProjectMemorySource(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static ProjectMemorySource parse(Object? raw) {
    final value = raw is String ? raw.trim() : '';
    for (final source in values) {
      if (source.storageKey == value) {
        return source;
      }
    }
    return ProjectMemorySource.explicit;
  }
}

class ProjectMemoryEntry {
  const ProjectMemoryEntry({
    required this.id,
    required this.text,
    required this.updatedAt,
    this.kind = ProjectMemoryKind.fact,
    this.source = ProjectMemorySource.explicit,
    this.deviceId = '',
    this.platform = '',
    this.createdAt,
    this.deleted = false,
  });

  final String id;
  final String text;
  final ProjectMemoryKind kind;
  final ProjectMemorySource source;
  final String deviceId;
  final String platform;
  final DateTime updatedAt;
  final DateTime? createdAt;
  final bool deleted;

  static const int maxTextLength = 240;

  String get dedupeKey =>
      '${kind.storageKey}\u0000${text.toLowerCase().replaceAll(RegExp(r'\s'), '')}';

  ProjectMemoryEntry copyWith({bool? deleted, DateTime? updatedAt}) {
    return ProjectMemoryEntry(
      id: id,
      text: text,
      kind: kind,
      source: source,
      deviceId: deviceId,
      platform: platform,
      updatedAt: updatedAt ?? this.updatedAt,
      createdAt: createdAt,
      deleted: deleted ?? this.deleted,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'kind': kind.storageKey,
    'text': text,
    'source': source.storageKey,
    'deviceId': deviceId,
    'platform': platform,
    'createdAt': (createdAt ?? updatedAt).millisecondsSinceEpoch,
    'updatedAt': updatedAt.millisecondsSinceEpoch,
    'deleted': deleted,
  };

  /// 容错解析：坏条目返回 null，由调用方跳过，不影响整份文档。
  static ProjectMemoryEntry? fromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'] is String ? (raw['id'] as String).trim() : '';
    if (id.isEmpty) {
      return null;
    }
    final deleted = raw['deleted'] == true;
    final text = raw['text'] is String ? (raw['text'] as String).trim() : '';
    if (text.isEmpty && !deleted) {
      return null;
    }
    final updatedAt = _time(raw['updatedAt']) ?? DateTime.now();
    return ProjectMemoryEntry(
      id: id,
      text: text.length > maxTextLength
          ? text.substring(0, maxTextLength)
          : text,
      kind: ProjectMemoryKind.parse(raw['kind']),
      source: ProjectMemorySource.parse(raw['source']),
      deviceId: raw['deviceId'] is String ? raw['deviceId'] as String : '',
      platform: raw['platform'] is String ? raw['platform'] as String : '',
      updatedAt: updatedAt,
      createdAt: _time(raw['createdAt']) ?? updatedAt,
      deleted: deleted,
    );
  }

  static DateTime? _time(Object? raw) {
    if (raw is int) {
      return DateTime.fromMillisecondsSinceEpoch(raw);
    }
    if (raw is String) {
      return DateTime.tryParse(raw);
    }
    return null;
  }
}

/// 一个工程的记忆文档。`revision` 只用于和服务端对齐，不参与条目合并。
class ProjectMemoryDoc {
  const ProjectMemoryDoc({
    required this.projectId,
    this.revision = 0,
    this.updatedAt,
    this.entries = const <ProjectMemoryEntry>[],
  });

  final String projectId;
  final int revision;
  final DateTime? updatedAt;
  final List<ProjectMemoryEntry> entries;

  static const int maxEntries = 100;
  static const int maxTextLength = ProjectMemoryEntry.maxTextLength;

  List<ProjectMemoryEntry> get visible =>
      entries.where((entry) => !entry.deleted).toList(growable: false);

  ProjectMemoryEntry? byId(String id) {
    for (final entry in entries) {
      if (entry.id == id) {
        return entry;
      }
    }
    return null;
  }

  ProjectMemoryDoc copyWith({
    int? revision,
    DateTime? updatedAt,
    List<ProjectMemoryEntry>? entries,
  }) {
    return ProjectMemoryDoc(
      projectId: projectId,
      revision: revision ?? this.revision,
      updatedAt: updatedAt ?? this.updatedAt,
      entries: entries ?? this.entries,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'projectId': projectId,
    'revision': revision,
    if (updatedAt != null) 'updatedAt': updatedAt!.millisecondsSinceEpoch,
    'entries': <Map<String, Object?>>[
      for (final entry in entries) entry.toJson(),
    ],
  };

  static ProjectMemoryDoc fromJson(String projectId, Object? raw) {
    if (raw is! Map) {
      return ProjectMemoryDoc(projectId: projectId);
    }
    final entries = <ProjectMemoryEntry>[];
    final rawEntries = raw['entries'];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        final entry = ProjectMemoryEntry.fromJson(item);
        if (entry != null) {
          entries.add(entry);
        }
      }
    }
    return ProjectMemoryDoc(
      projectId: projectId,
      revision: raw['revision'] is int ? raw['revision'] as int : 0,
      updatedAt: ProjectMemoryEntry._time(raw['updatedAt']),
      entries: entries,
    );
  }

  /// 条目级 LWW 合并：`updatedAt` 大者胜，相同时 `deviceId` 字典序大者胜。
  static List<ProjectMemoryEntry> merge(
    Iterable<ProjectMemoryEntry> existing,
    Iterable<ProjectMemoryEntry> incoming, {
    DateTime? now,
  }) {
    final byId = <String, ProjectMemoryEntry>{
      for (final entry in existing) entry.id: entry,
    };
    for (final entry in incoming) {
      final current = byId[entry.id];
      if (current == null) {
        byId[entry.id] = entry;
        continue;
      }
      final wins =
          entry.updatedAt.isAfter(current.updatedAt) ||
          (entry.updatedAt.isAtSameMomentAs(current.updatedAt) &&
              entry.deviceId.compareTo(current.deviceId) >= 0);
      if (!wins) {
        continue;
      }
      byId[entry.id] = ProjectMemoryEntry(
        id: entry.id,
        text: entry.text,
        kind: entry.kind,
        source: entry.source,
        deviceId: entry.deviceId,
        platform: entry.platform,
        updatedAt: entry.updatedAt,
        createdAt: current.createdAt ?? entry.createdAt,
        deleted: entry.deleted,
      );
    }
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 30));
    final merged =
        byId.values
            .where((entry) => !entry.deleted || entry.updatedAt.isAfter(cutoff))
            .toList(growable: false)
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return merged.length > maxEntries ? merged.sublist(0, maxEntries) : merged;
  }

  /// 合并另一份文档（通常是服务端返回的权威结果）。
  ProjectMemoryDoc mergedWith(ProjectMemoryDoc other) {
    return copyWith(
      revision: other.revision > revision ? other.revision : revision,
      updatedAt: other.updatedAt ?? updatedAt,
      entries: merge(entries, other.entries),
    );
  }
}
