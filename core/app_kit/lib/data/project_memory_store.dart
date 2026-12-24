import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../models/project_memory.dart';
import 'app_config.dart';

/// 工程记忆的本地持久化：一个工程一个文件。
///
/// `<数据目录>/agent_memory/projects/<projectId>.json`。按工程拆分是为了避免
/// 多个工程的记忆互相挤占条数上限（旧的 `agent_memory.json` 是全局 100 条）。
///
/// 文件本身不进备份、不进仓库；同步由 `ProjectMemorySync` 负责。写操作全部
/// 走同一个队列，避免 `load → modify → save` 互相覆盖。
class ProjectMemoryStore {
  ProjectMemoryStore({Directory? rootDirectory, AppConfig? config})
    : rootDirectory =
          rootDirectory ?? (config ?? AppConfig.instance).rootDirectory;

  final Directory rootDirectory;

  Future<void> _writeQueue = Future<void>.value();

  Future<void> get idle => _writeQueue;

  Directory get _projectsDirectory =>
      Directory(p.join(rootDirectory.path, 'agent_memory', 'projects'));

  static const String fileNameSuffix = '.json';

  /// 未登录 / 无远程地址时使用的本地工程 id：按规范化绝对路径取 hash。
  static String localIdFor(String projectPath) {
    final normalized = p.normalize(p.absolute(projectPath)).toLowerCase();
    final digest = sha1.convert(utf8.encode(normalized)).toString();
    return 'local_${digest.substring(0, 16)}';
  }

  /// 稳定的本机标识，写进每条记忆用于多设备 LWW 的决胜。
  Future<String> deviceId() async {
    final file = File(p.join(rootDirectory.path, 'agent_memory', 'device_id'));
    try {
      if (await file.exists()) {
        final value = (await file.readAsString()).trim();
        if (value.isNotEmpty) {
          return value;
        }
      }
      final value =
          'dev_${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
      await file.parent.create(recursive: true);
      await file.writeAsString(value);
      return value;
    } catch (error) {
      AppLogger.instance.debug('ProjectMemory', '读写本机标识失败：$error');
      return 'dev_unknown';
    }
  }

  File fileFor(String projectId) {
    final safe = projectId.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return File(
      p.join(
        _projectsDirectory.path,
        '${safe.isEmpty ? 'local' : safe}$fileNameSuffix',
      ),
    );
  }

  Future<ProjectMemoryDoc> load(String projectId) async {
    final file = fileFor(projectId);
    try {
      if (!await file.exists()) {
        return ProjectMemoryDoc(projectId: projectId);
      }
      final raw = jsonDecode(await file.readAsString());
      return ProjectMemoryDoc.fromJson(projectId, raw);
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProjectMemory',
        '读取工程记忆失败：${file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return ProjectMemoryDoc(projectId: projectId);
    }
  }

  Future<void> save(ProjectMemoryDoc doc) {
    final next = _writeQueue.then((_) => _save(doc));
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  Future<void> _save(ProjectMemoryDoc doc) async {
    final file = fileFor(doc.projectId);
    await file.parent.create(recursive: true);
    await writeStringAtomically(file, jsonEncode(doc.toJson()));
  }

  /// 新增或刷新一条记忆；同 `kind` 同文本视为同一条（刷新时间）。
  Future<ProjectMemoryDoc> remember(
    String projectId, {
    required String text,
    ProjectMemoryKind kind = ProjectMemoryKind.fact,
    ProjectMemorySource source = ProjectMemorySource.explicit,
    String deviceId = '',
    String platform = '',
  }) async {
    final normalized = text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) {
      return load(projectId);
    }
    final value = normalized.length > ProjectMemoryEntry.maxTextLength
        ? normalized.substring(0, ProjectMemoryEntry.maxTextLength)
        : normalized;
    return _mutate(projectId, (doc) {
      final now = DateTime.now();
      final probe = ProjectMemoryEntry(
        id: 'probe',
        text: value,
        kind: kind,
        updatedAt: now,
      );
      ProjectMemoryEntry? existing;
      for (final entry in doc.entries) {
        if (!entry.deleted && entry.dedupeKey == probe.dedupeKey) {
          existing = entry;
          break;
        }
      }
      final entry = ProjectMemoryEntry(
        id: existing?.id ?? 'pm_${now.microsecondsSinceEpoch}',
        text: value,
        kind: kind,
        source: source,
        deviceId: deviceId,
        platform: platform,
        updatedAt: now,
        createdAt: existing?.createdAt ?? now,
      );
      return doc.copyWith(
        updatedAt: now,
        entries: ProjectMemoryDoc.merge(
          doc.entries.where((item) => item.id != entry.id),
          <ProjectMemoryEntry>[entry],
          now: now,
        ),
      );
    });
  }

  /// 删除一条记忆（写墓碑，供多设备同步收敛）。
  Future<ProjectMemoryDoc> forget(
    String projectId,
    String entryId, {
    String deviceId = '',
  }) {
    return _mutate(projectId, (doc) {
      final existing = doc.byId(entryId);
      if (existing == null) {
        return doc;
      }
      final now = DateTime.now();
      return doc.copyWith(
        updatedAt: now,
        entries: ProjectMemoryDoc.merge(doc.entries, <ProjectMemoryEntry>[
          ProjectMemoryEntry(
            id: existing.id,
            text: existing.text,
            kind: existing.kind,
            source: existing.source,
            deviceId: deviceId,
            platform: existing.platform,
            updatedAt: now,
            createdAt: existing.createdAt,
            deleted: true,
          ),
        ], now: now),
      );
    });
  }

  /// 用规则派生结果替换「规则来源」的条目；`explicit` / `llm` 条目不动。
  Future<ProjectMemoryDoc> replaceDerived(
    String projectId,
    List<ProjectMemoryEntry> derived, {
    String deviceId = '',
  }) {
    return _mutate(projectId, (doc) {
      final now = DateTime.now();
      final incomingIds = <String>{for (final entry in derived) entry.id};
      final tombstones = <ProjectMemoryEntry>[
        for (final entry in doc.entries)
          if (entry.source == ProjectMemorySource.derived &&
              !entry.deleted &&
              !incomingIds.contains(entry.id))
            ProjectMemoryEntry(
              id: entry.id,
              text: entry.text,
              kind: entry.kind,
              source: entry.source,
              deviceId: deviceId,
              platform: entry.platform,
              updatedAt: now,
              createdAt: entry.createdAt,
              deleted: true,
            ),
      ];
      final upserts = <ProjectMemoryEntry>[
        for (final entry in derived)
          if (_sameDerived(doc.byId(entry.id), entry))
            // 文本没变就不刷新时间，避免每次打开工程都推一次新 revision。
            doc.byId(entry.id)!
          else
            ProjectMemoryEntry(
              id: entry.id,
              text: entry.text,
              kind: entry.kind,
              source: ProjectMemorySource.derived,
              deviceId: deviceId,
              platform: entry.platform,
              updatedAt: now,
              createdAt:
                  doc.byId(entry.id)?.createdAt ?? entry.createdAt ?? now,
            ),
      ];
      if (tombstones.isEmpty && upserts.isEmpty) {
        return doc;
      }
      return doc.copyWith(
        updatedAt: now,
        entries: ProjectMemoryDoc.merge(doc.entries, <ProjectMemoryEntry>[
          ...tombstones,
          ...upserts,
        ], now: now),
      );
    });
  }

  /// 合并服务端返回的权威文档（保留本地尚未推送的条目）。
  Future<ProjectMemoryDoc> applyRemote(
    String projectId,
    ProjectMemoryDoc remote,
  ) {
    return _mutate(projectId, (doc) {
      final merged = doc.mergedWith(remote);
      return merged.copyWith(
        revision: remote.revision > doc.revision
            ? remote.revision
            : doc.revision,
      );
    });
  }

  /// 清空本地缓存的 revision（服务端 404 / 删除时用）。
  Future<ProjectMemoryDoc> resetRevision(String projectId) {
    return _mutate(projectId, (doc) => doc.copyWith(revision: 0));
  }

  /// 把登录前的本地记忆并进云端工程 id；成功后删除本地临时文件。
  Future<void> migrateLocal(String localId, String projectId) async {
    if (localId == projectId) {
      return;
    }
    final localFile = fileFor(localId);
    if (!await localFile.exists()) {
      return;
    }
    final localDoc = await load(localId);
    if (localDoc.entries.isNotEmpty) {
      await _mutate(
        projectId,
        (doc) => doc.copyWith(
          updatedAt: DateTime.now(),
          entries: ProjectMemoryDoc.merge(doc.entries, localDoc.entries),
        ),
      );
    }
    try {
      await localFile.delete();
    } catch (error) {
      AppLogger.instance.debug('ProjectMemory', '删除本地迁移文件失败：$error');
    }
  }

  static bool _sameDerived(
    ProjectMemoryEntry? existing,
    ProjectMemoryEntry incoming,
  ) {
    return existing != null &&
        !existing.deleted &&
        existing.source == ProjectMemorySource.derived &&
        existing.text == incoming.text &&
        existing.kind == incoming.kind &&
        existing.platform == incoming.platform;
  }

  Future<ProjectMemoryDoc> _mutate(
    String projectId,
    ProjectMemoryDoc Function(ProjectMemoryDoc doc) update,
  ) async {
    final next = _writeQueue.then((_) async {
      final doc = await load(projectId);
      final updated = update(doc);
      await _save(updated);
      return updated;
    });
    _writeQueue = next.then((_) {}, onError: (Object _) {});
    return next;
  }
}
