import 'dart:io';

/// 官方插件源码目录：与 `LGroup/` 并列的 `lg-plugin` 仓库。
///
/// 插件源码已从 `desktop/plugins/official` 迁出；检出工作区时把 `lg-plugin`
/// 放在 `LGroup` 同级目录即可。CI 也需要检出它（见 `.github/workflows/ci.yaml`）。
const String pluginSourceRoot = '../../lg-plugin';

/// 官方插件源码是否已检出；未检出时相关用例跳过而不是报路径不存在。
bool get pluginSourceAvailable => Directory(pluginSourceRoot).existsSync();

/// 枚举官方插件目录（只认带 `manifest.json` 的子目录）。
List<Directory> pluginSourceDirectories() {
  final root = Directory(pluginSourceRoot);
  if (!root.existsSync()) {
    return const <Directory>[];
  }
  final result = <Directory>[];
  for (final entity in root.listSync(followLinks: false)) {
    if (entity is Directory &&
        File('${entity.path}/manifest.json').existsSync()) {
      result.add(entity);
    }
  }
  result.sort((a, b) => a.path.compareTo(b.path));
  return result;
}

/// 官方插件的绝对路径片段：`<pluginSourceRoot>/<id>`；调用方只传相对文件名。
String pluginSourcePath(String id, [String relative = '']) {
  final base = '$pluginSourceRoot/$id';
  return relative.isEmpty ? base : '$base/$relative';
}
