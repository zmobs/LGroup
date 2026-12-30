import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_logger.dart';
import '../core/atomic_file.dart';
import '../core/project_grouping.dart';

/// 工程分组顺序的持久化（`<数据目录>/project_groups.json`）。
///
/// 只保存分组名与顺序；工程本身的分组记在 `recent_projects.json` 的记录上，
/// 删除分组时调用方负责把成员迁回未分组。
class ProjectGroupsStore {
  ProjectGroupsStore(Directory dataDirectory)
    : _file = File(p.join(dataDirectory.path, 'project_groups.json'));

  final File _file;

  Future<List<String>> load() async {
    try {
      if (!await _file.exists()) {
        return const <String>[];
      }
      final decoded = jsonDecode(await _file.readAsString());
      final raw = decoded is Map ? decoded['order'] : decoded;
      if (raw is! List) {
        return const <String>[];
      }
      return normalizeGroupOrder(raw.whereType<String>());
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ProjectGroupsStore',
        '读取工程分组失败：${_file.path}',
        error: error,
        stackTrace: stackTrace,
      );
      return const <String>[];
    }
  }

  Future<void> save(Iterable<String> names) async {
    final order = normalizeGroupOrder(names);
    await writeStringAtomically(
      _file,
      const JsonEncoder.withIndent('  ')
          .convert({'version': 1, 'order': order}),
    );
  }
}
