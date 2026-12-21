import 'dart:io';

import 'package:path/path.dart' as p;

final RegExp _controlCharacters = RegExp(r'[\x00-\x1f\x7f]');
final RegExp _trailingDotsOrSpaces = RegExp(r'[ .]+$');
final RegExp _reservedWindowsNames = RegExp(
  r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
  caseSensitive: false,
);

/// 把备份中的相对路径拆成安全路径段。
///
/// 返回 null 表示路径为空、试图跳出根目录，或包含 Windows 无法安全写入的
/// 名称（盘符、控制字符、保留设备名、结尾的点或空格）。
List<String>? safeBackupPathSegments(String relativePath) {
  if (relativePath.isEmpty) {
    return null;
  }
  final segments = relativePath.split(RegExp(r'[\\/]+'));
  final result = <String>[];
  for (final segment in segments) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains(':') ||
        _controlCharacters.hasMatch(segment) ||
        _trailingDotsOrSpaces.hasMatch(segment)) {
      return null;
    }
    final stem = segment.split('.').first;
    if (_reservedWindowsNames.hasMatch(stem)) {
      return null;
    }
    result.add(segment);
  }
  return result;
}

/// 计算 [root] 下对应的本地文件，路径非法时返回 null。
File? safeLocalBackupFile(Directory root, String relativePath) {
  final segments = safeBackupPathSegments(relativePath);
  if (segments == null) {
    return null;
  }
  final rootPath = p.normalize(root.path);
  final targetPath = p.normalize(p.joinAll([rootPath, ...segments]));
  if (!p.isWithin(rootPath, targetPath)) {
    return null;
  }
  return File(targetPath);
}

/// 计算备份根目录下的远端绝对路径，路径非法时返回 null。
String? safeRemoteBackupPath(String root, String relativePath) {
  final segments = safeBackupPathSegments(relativePath);
  if (segments == null) {
    return null;
  }
  return '${root.replaceFirst(RegExp(r'/+$'), '')}/${segments.join('/')}';
}
