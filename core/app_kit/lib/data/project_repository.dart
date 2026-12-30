import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../models/project_capability.dart';
import '../models/project_record.dart';

class ProjectRepository {
  ProjectRepository(this.dataDirectory)
    : _file = File(p.join(dataDirectory.path, 'recent_projects.json'));

  static const int _maxRecords = 30;

  final Directory dataDirectory;
  final File _file;

  /// 写操作串行队列：所有「读 → 改 → 写」都排在这里，避免并发写回互相覆盖。
  Future<void> _writeQueue = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _writeQueue.then((_) => action());
    _writeQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<List<ProjectRecord>> load() async {
    try {
      if (!await _file.exists()) {
        return [];
      }
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! List) {
        return [];
      }
      final records = <ProjectRecord>[];
      for (final item in decoded) {
        if (item is! Map) {
          continue;
        }
        final record = ProjectRecord.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (record.path.isEmpty) {
          continue;
        }
        records.add(record);
      }
      records.sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
      return records;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProjectRepository',
        '读取最近工程失败：${_file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return [];
    }
  }

  Future<List<ProjectRecord>> touch(String path) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      final index = records.indexWhere(
        (record) => _isSamePath(record.path, normalized),
      );
      final previous = index >= 0 ? records[index] : null;
      final now = DateTime.now();
      final name = _nameFor(normalized);

      records.removeWhere((record) => _isSamePath(record.path, normalized));
      records.insert(
        0,
        ProjectRecord(
          path: normalized,
          name: name,
          lastOpenedAt: now,
          group: previous?.group ?? kUngroupedProjects,
          alias: previous?.alias ?? '',
          capabilityStates: previous?.capabilityStates ?? const {},
        ),
      );
      final trimmed = records.take(_maxRecords).toList();
      await _save(trimmed);
      return trimmed;
    });
  }

  /// 把账号里的工程绑定到本机目录（下载完成或手动设置本地路径）。
  ///
  /// 与 [touch] 的差别：名称、分组、别名来自账号清单，不被目录名覆盖；
  /// 同一路径已有记录时保留能力执行状态，避免重新绑定时丢掉构建基线。
  Future<List<ProjectRecord>> bind({
    required String path,
    required String name,
    String group = kUngroupedProjects,
    String alias = '',
  }) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      final index = records.indexWhere(
        (record) => _isSamePath(record.path, normalized),
      );
      final previous = index >= 0 ? records[index] : null;
      final trimmedName = name.trim();
      records.removeWhere((record) => _isSamePath(record.path, normalized));
      records.insert(
        0,
        ProjectRecord(
          path: normalized,
          name: trimmedName.isEmpty ? _nameFor(normalized) : trimmedName,
          lastOpenedAt: DateTime.now(),
          group: group.trim(),
          alias: alias.trim(),
          capabilityStates: previous?.capabilityStates ?? const {},
        ),
      );
      final trimmed = records.take(_maxRecords).toList();
      await _save(trimmed);
      return trimmed;
    });
  }

  /// 把工程移动到指定分组；返回更新后的记录列表。
  Future<List<ProjectRecord>> assignGroup(String path, String group) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      final index = records.indexWhere(
        (record) => _isSamePath(record.path, normalized),
      );
      if (index >= 0) {
        records[index] = records[index].withGroup(group);
        await replaceAll(records);
      }
      return records;
    });
  }

  /// 设置工程别名；传入空白表示清除别名。返回更新后的记录列表。
  Future<List<ProjectRecord>> setAlias(String path, String alias) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      final index = records.indexWhere(
        (record) => _isSamePath(record.path, normalized),
      );
      if (index >= 0) {
        records[index] = records[index].withAlias(alias);
        await replaceAll(records);
      }
      return records;
    });
  }

  /// 重命名分组，成员记录一起迁移。
  Future<List<ProjectRecord>> renameGroup(String from, String to) {
    return _serialized(() async {
      final source = from.trim();
      final target = to.trim();
      if (source.isEmpty || source == target) {
        return load();
      }
      final records = await load();
      for (var index = 0; index < records.length; index++) {
        if (records[index].group.trim() == source) {
          records[index] = records[index].withGroup(target);
        }
      }
      await replaceAll(records);
      return records;
    });
  }

  /// 删除分组，成员迁回未分组。
  Future<List<ProjectRecord>> clearGroup(String group) {
    return _serialized(() async {
      final name = group.trim();
      if (name.isEmpty) {
        return load();
      }
      final records = await load();
      for (var index = 0; index < records.length; index++) {
        if (records[index].group.trim() == name) {
          records[index] = records[index].withGroup(kUngroupedProjects);
        }
      }
      await replaceAll(records);
      return records;
    });
  }

  Future<List<ProjectRecord>> remove(String path) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      records.removeWhere((record) => _isSamePath(record.path, normalized));
      await _save(records);
      return records;
    });
  }

  /// 原子地更新某个工程的能力执行状态，返回更新后的记录（找不到工程时 null）。
  ///
  /// 与 `load + withCapabilityState + replaceAll` 的差别在于整段在写队列里执行：
  /// 两个构建同时结束、或同时触发 `touch` 时，不会后写的记录覆盖前一个。
  Future<ProjectRecord?> updateCapabilityState(
    String path,
    String capabilityId,
    CapabilityState state,
  ) {
    return _serialized(() async {
      final normalized = _normalize(path);
      final records = await load();
      final index = records.indexWhere(
        (record) => _isSamePath(record.path, normalized),
      );
      if (index < 0) {
        return null;
      }
      final updated = records[index].withCapabilityState(capabilityId, state);
      records[index] = updated;
      await _save(records);
      return updated;
    });
  }

  Future<void> replaceAll(Iterable<ProjectRecord> records) async {
    final sorted = records.toList()
      ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
    await _save(sorted.take(_maxRecords).toList());
  }

  Future<void> _save(List<ProjectRecord> records) {
    return writeStringAtomically(
      _file,
      jsonEncode(records.map((record) => record.toJson()).toList()),
    );
  }

  String _normalize(String path) {
    final absolute = p.normalize(p.absolute(path));
    return p.normalize(absolute);
  }

  String _nameFor(String path) {
    final name = p.basename(path);
    return name.trim().isEmpty ? path : name;
  }

  bool _isSamePath(String a, String b) {
    if (a == b) {
      return true;
    }
    return p.equals(p.normalize(a), p.normalize(b));
  }
}
