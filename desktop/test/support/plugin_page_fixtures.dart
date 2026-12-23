import 'dart:convert';
import 'dart:io';

final class PluginPageFixture {
  const PluginPageFixture({
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
  });

  final Map<String, Object?> state;
  final Map<String, Object?> form;
}

/// 读取 `test/golden/plugin_pages/fixtures.json`（相对 `desktop/` 工作目录）。
///
/// 文件不存在时返回空表：golden 仍可用空态生成，只是页面内容较少。
Future<Map<String, PluginPageFixture>> loadPluginPageFixtures({
  String path = 'test/golden/plugin_pages/fixtures.json',
}) async {
  final file = File(path);
  if (!await file.exists()) {
    return const <String, PluginPageFixture>{};
  }
  final decoded = jsonDecode(await file.readAsString());
  if (decoded is! Map<String, Object?>) {
    throw FormatException('$path 必须是 JSON 对象');
  }
  final result = <String, PluginPageFixture>{};
  for (final entry in decoded.entries) {
    final value = entry.value;
    if (value is! Map<String, Object?>) {
      throw FormatException('$path 的 ${entry.key} 必须是对象');
    }
    final state = value['state'];
    final form = value['form'];
    result[entry.key] = PluginPageFixture(
      state: state is Map<String, Object?> ? state : const <String, Object?>{},
      form: form is Map<String, Object?> ? form : const <String, Object?>{},
    );
  }
  return result;
}
