import 'dart:io';

import '../models/project_record.dart';

/// 检查工程记录指向的目录是否还在磁盘上。
///
/// 工程目录可能被用户在资源管理器里删除或改名，应用本身收不到任何通知，
/// 只有主动检查才能发现这些失效记录，并提示用户清理。
class ProjectPresenceService {
  const ProjectPresenceService();

  /// 返回目录已经不存在的工程记录。
  Future<List<ProjectRecord>> findMissing(List<ProjectRecord> records) async {
    final missing = <ProjectRecord>[];
    for (final record in records) {
      if (!await Directory(record.path).exists()) {
        missing.add(record);
      }
    }
    return missing;
  }
}
