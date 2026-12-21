import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../models/build_record.dart';

/// 构建历史的本机存储：`<数据目录>/build_history.json`。
///
/// 每次成功构建追加一条记录，带保留策略（每个工程 × 构建环境最多
/// [maxPerCapability] 条、总量最多 [maxTotal] 条），避免主记录无限膨胀。
/// 写入走串行队列 + 原子替换，多个构建几乎同时结束也不会互相覆盖。
class BuildHistoryStore {
  BuildHistoryStore(
    this.dataDirectory, {
    this.maxPerCapability = 20,
    this.maxTotal = 400,
  });

  final Directory dataDirectory;
  final int maxPerCapability;
  final int maxTotal;

  File get file => File(p.join(dataDirectory.path, 'build_history.json'));

  static const String _tag = 'BuildHistory';

  Future<void> _writeQueue = Future<void>.value();

  List<BuildRecord>? _cache;

  /// 读取全部记录（按完成时间从新到旧）。
  Future<List<BuildRecord>> load() async {
    final cached = _cache;
    if (cached != null) {
      return List<BuildRecord>.unmodifiable(cached);
    }
    final records = await _read();
    _cache = records;
    return List<BuildRecord>.unmodifiable(records);
  }

  Future<List<BuildRecord>> _read() async {
    try {
      if (!await file.exists()) {
        return <BuildRecord>[];
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) {
        return <BuildRecord>[];
      }
      final records = <BuildRecord>[];
      for (final item in decoded) {
        final record = BuildRecord.fromJson(item);
        if (record != null) {
          records.add(record);
        }
      }
      records.sort((a, b) => b.finishedAt.compareTo(a.finishedAt));
      return records;
    } on Object catch (error) {
      AppLogger.instance.warn(_tag, '读取构建历史失败，按空历史处理', error: error);
      return <BuildRecord>[];
    }
  }

  /// 追加一条构建记录；同一工程同一环境的记录按保留策略裁剪。
  Future<void> append(BuildRecord record) {
    final next = _writeQueue.then((_) async {
      final records = await _read();
      records.removeWhere(
        (item) =>
            item.finishedAt == record.finishedAt &&
            _sameProject(item.projectPath, record.projectPath) &&
            item.capabilityId == record.capabilityId,
      );
      records.insert(0, record);
      records.sort((a, b) => b.finishedAt.compareTo(a.finishedAt));
      final trimmed = _trim(records);
      await _save(trimmed);
      _cache = trimmed;
    });
    // 队列本身不因为一次失败而中断；调用方拿到的是这一次的真实结果。
    _writeQueue = next.catchError((Object _) {});
    return next;
  }

  /// 某个工程某个构建环境最近一条有产物的记录。
  Future<BuildRecord?> latest(String projectPath, String capabilityId) async {
    final records = await load();
    for (final record in records) {
      if (record.capabilityId == capabilityId &&
          record.hasArtifacts &&
          _sameProject(record.projectPath, projectPath)) {
        return record;
      }
    }
    return null;
  }

  /// 某个工程某个构建环境的记录（从新到旧）。
  Future<List<BuildRecord>> history(
    String projectPath,
    String capabilityId,
  ) async {
    final records = await load();
    return records
        .where(
          (record) =>
              record.capabilityId == capabilityId &&
              _sameProject(record.projectPath, projectPath),
        )
        .toList(growable: false);
  }

  List<BuildRecord> _trim(List<BuildRecord> records) {
    final perKey = <String, int>{};
    final kept = <BuildRecord>[];
    for (final record in records) {
      final key = '${_fold(record.projectPath)}\u001f${record.capabilityId}';
      final count = perKey[key] ?? 0;
      if (count >= maxPerCapability) {
        continue;
      }
      perKey[key] = count + 1;
      kept.add(record);
      if (kept.length >= maxTotal) {
        break;
      }
    }
    return kept;
  }

  Future<void> _save(List<BuildRecord> records) {
    return writeStringAtomically(
      file,
      jsonEncode(records.map((record) => record.toJson()).toList()),
    );
  }

  bool _sameProject(String a, String b) => _fold(a) == _fold(b);

  String _fold(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}
