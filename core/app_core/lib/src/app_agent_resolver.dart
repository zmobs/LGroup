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

  /// 能否被受控调用执行；Node 脚本由解释器启动，也算可执行。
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
    final path = AppCatalog.resolveGlobPath(resolvedRaw);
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
  if (lower.endsWith('.exe') ||
      lower.endsWith('.cmd') ||
      lower.endsWith('.bat') ||
      lower.endsWith('.com')) {
    return true;
  }
  return AppCatalog.isNodeScript(path);
}
