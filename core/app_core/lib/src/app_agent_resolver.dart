import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_catalog.dart';
import 'app_definition.dart';

/// 解析到的一条智能体入口。
class AppAgentExecutable {
  const AppAgentExecutable({
    required this.path,
    required this.bundled,
    required this.runnable,
  });

  final String path;

  /// true 表示来自桌面端内置目录。
  final bool bundled;

  /// 能否被 `Process.start` 直接执行；Node 脚本等属于 false。
  final bool runnable;
}

/// 解析内置智能体入口：展开环境变量与 `*` 目录段，返回最新版本里的文件。
///
/// 内置路径带版本号（`versions/5.13.2/...`），这里按修改时间倒序选最新命中项，
/// 桌面端升级后自动指向新版本。
AppAgentExecutable? resolveBundledAgent(
  AppAgentBinding binding, {
  String appExecutable = '',
}) {
  for (final raw in binding.bundledPaths) {
    final resolvedRaw = appExecutable.trim().isEmpty
        ? raw
        : raw.replaceAll('{appDir}', p.dirname(appExecutable));
    final path = _resolveGlob(resolvedRaw);
    if (path != null) {
      return AppAgentExecutable(
        path: path,
        bundled: true,
        runnable: _isRunnable(path),
      );
    }
  }
  return null;
}

bool _isRunnable(String path) {
  final lower = path.toLowerCase();
  return lower.endsWith('.exe') ||
      lower.endsWith('.cmd') ||
      lower.endsWith('.bat');
}

String? _resolveGlob(String raw) {
  final expanded = AppCatalog.expandPath(raw).trim();
  if (expanded.isEmpty) {
    return null;
  }
  final segments = p.split(expanded);
  if (segments.isEmpty) {
    return null;
  }
  var roots = <String>[segments.first];
  for (final segment in segments.skip(1)) {
    final next = <String>[];
    for (final root in roots) {
      if (!segment.contains('*')) {
        next.add(p.join(root, segment));
        continue;
      }
      final directory = Directory(root);
      if (!directory.existsSync()) {
        continue;
      }
      final pattern = RegExp(
        '^${segment.split('*').map(RegExp.escape).join('.*')}\$',
        caseSensitive: false,
      );
      final matches = directory
          .listSync(followLinks: false)
          .where((entity) => pattern.hasMatch(p.basename(entity.path)))
          .toList();
      matches.sort((a, b) {
        final aTime = a.statSync().modified;
        final bTime = b.statSync().modified;
        return bTime.compareTo(aTime);
      });
      for (final match in matches) {
        next.add(match.path);
      }
    }
    roots = next;
    if (roots.isEmpty) {
      return null;
    }
  }
  for (final root in roots) {
    if (File(root).existsSync()) {
      return root;
    }
  }
  return null;
}
