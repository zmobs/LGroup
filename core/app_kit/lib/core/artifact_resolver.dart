import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_logger.dart';

/// 一个匹配到的产物文件及其修改时间。
class ArtifactInfo {
  const ArtifactInfo({required this.path, required this.modified});

  final String path;
  final DateTime modified;
}

/// 解析「产物通配符」，找到产物文件。
///
/// 打包脚本每次都会换一个带时间戳的目录（例如
/// `dist\debug\admin\geo_client-admin-debug-1.0.0+1-20261114-0933-xxxx\`），
/// 快捷入口无法写死路径，所以这里允许用户在入口里填一段通配符：
///
///     D:\proj\dist\debug\admin\*\geo_client_admin.exe
///
/// 支持 `*`（同一层任意字符）、`?`（单个字符）与 `**`（递归任意层）。
/// 旧产物不会被删除，因此一个通配符通常能命中多个历史版本。
class ArtifactResolver {
  const ArtifactResolver();

  /// 单次解析最多收集多少个候选，避免 `**` 写宽后扫描整个磁盘。
  static const int maxCandidates = 2000;

  /// `**` 最多向下展开几层。
  static const int maxDepth = 8;

  /// 解析通配符并返回最新的文件路径；没有命中时返回 null。
  ///
  /// 不含通配符时按普通路径处理：文件存在就返回，不存在返回 null。
  static Future<String?> findLatest(String pattern) async {
    final artifacts = await listArtifacts(pattern);
    return artifacts.isEmpty ? null : artifacts.first.path;
  }

  /// 列出所有命中的产物，按修改时间从新到旧排序。
  ///
  /// 打包脚本按时间戳目录输出时旧版本会一直留在磁盘上，这里把它们全部返回，
  /// 供界面展示历史版本；不含通配符时最多返回一个文件。
  static Future<List<ArtifactInfo>> listArtifacts(String pattern) async {
    final matches = await findMatches(pattern);
    final seen = <String>{};
    final result = <ArtifactInfo>[];
    for (final path in matches) {
      if (!seen.add(path)) {
        continue;
      }
      try {
        final file = File(path);
        if (!await file.exists()) {
          continue;
        }
        result.add(
          ArtifactInfo(path: path, modified: await file.lastModified()),
        );
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'ArtifactResolver',
          '读取产物文件信息失败：$path',
          error: error,
          stackTrace: stackTrace,
        );
        // 文件在解析与读取之间被删除或不可访问，跳过即可。
      }
    }
    result.sort((a, b) => b.modified.compareTo(a.modified));
    return result;
  }

  /// 展开通配符，返回所有命中的文件路径（不保证唯一，调用方按需去重）。
  static Future<List<String>> findMatches(String pattern) async {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) {
      return const [];
    }
    final normalized = p.normalize(trimmed);
    if (!hasWildcard(normalized)) {
      return await File(normalized).exists() ? [normalized] : const [];
    }

    final segments = normalized
        .split(RegExp(r'[\\/]+'))
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      return const [];
    }

    // 首段可能是盘符（`D:`）或 UNC 前缀，其余段逐级展开。
    var directories = <String>[segments.first];
    for (var index = 1; index < segments.length; index++) {
      final isLast = index == segments.length - 1;
      if (isLast) {
        return _expandFiles(directories, segments[index]);
      }
      directories = await _expandDirectories(directories, segments[index]);
      if (directories.isEmpty || directories.length > maxCandidates) {
        return const [];
      }
    }
    return const [];
  }

  /// 一段路径里是否含通配符。
  static bool hasWildcard(String path) =>
      path.contains('*') || path.contains('?');

  static Future<List<String>> _expandDirectories(
    List<String> parents,
    String segment,
  ) async {
    final result = <String>[];
    for (final parent in parents) {
      if (segment == '**') {
        result.add(parent);
        await _collectDescendants(parent, 0, result);
        continue;
      }
      if (!hasWildcard(segment)) {
        final candidate = p.join(parent, segment);
        if (await Directory(candidate).exists()) {
          result.add(candidate);
        }
        continue;
      }
      final regex = _segmentRegex(segment);
      await _forEachChild(parent, (entity) async {
        if (entity is Directory && regex.hasMatch(p.basename(entity.path))) {
          result.add(entity.path);
        }
      });
      if (result.length > maxCandidates) {
        return result;
      }
    }
    return result;
  }

  static Future<List<String>> _expandFiles(
    List<String> parents,
    String segment,
  ) async {
    final result = <String>[];
    for (final parent in parents) {
      if (!hasWildcard(segment)) {
        final candidate = p.join(parent, segment);
        if (await File(candidate).exists()) {
          result.add(candidate);
        }
        continue;
      }
      final regex = _segmentRegex(segment);
      await _forEachChild(parent, (entity) async {
        if (entity is File && regex.hasMatch(p.basename(entity.path))) {
          result.add(entity.path);
        }
      });
      if (result.length > maxCandidates) {
        return result;
      }
    }
    return result;
  }

  static Future<void> _collectDescendants(
    String directory,
    int depth,
    List<String> result,
  ) async {
    if (depth >= maxDepth || result.length > maxCandidates) {
      return;
    }
    await _forEachChild(directory, (entity) async {
      if (entity is! Directory) {
        return;
      }
      result.add(entity.path);
      await _collectDescendants(entity.path, depth + 1, result);
    });
  }

  static Future<void> _forEachChild(
    String directory,
    Future<void> Function(FileSystemEntity entity) action,
  ) async {
    try {
      await for (final entity in Directory(
        directory,
      ).list(followLinks: false)) {
        await action(entity);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'ArtifactResolver',
        '枚举目录失败：$directory',
        error: error,
        stackTrace: stackTrace,
      );
      // 目录不存在、无权限或枚举中断：当成没有命中。
    }
  }

  static RegExp _segmentRegex(String segment) {
    final buffer = StringBuffer('^');
    for (final rune in segment.runes) {
      final char = String.fromCharCode(rune);
      if (char == '*') {
        buffer.write('.*');
      } else if (char == '?') {
        buffer.write('.');
      } else {
        buffer.write(RegExp.escape(char));
      }
    }
    buffer.write(r'$');
    return RegExp(buffer.toString());
  }
}
