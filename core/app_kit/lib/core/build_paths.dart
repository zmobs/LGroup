import 'package:path/path.dart' as p;

/// 把工程构建里配置的路径解析成可直接使用的绝对路径。
///
/// 打包脚本与产物通配符既可以写绝对路径，也可以写相对工程根的路径：
/// 相对路径按工程目录拼接，这样工程换盘符或换机器后配置仍然可用。
String resolveBuildPath(String projectPath, String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  if (p.isAbsolute(trimmed)) {
    return p.normalize(trimmed);
  }
  return p.normalize(p.join(projectPath, trimmed));
}
