import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 与主力端 `AppConfig` / `remind` CLI 一致的根目录解析。
///
/// `platform` 供测试注入（`windows` / `macos` / `linux`），默认取当前系统。
String resolveDoBuilderRoot({
  Map<String, String>? environment,
  String? platform,
}) {
  final env = environment ?? Platform.environment;
  final os = (platform ?? Platform.operatingSystem).toLowerCase();
  if (os == 'macos') {
    final home = _trimmed(env['HOME']);
    if (home != null) {
      return p.join(home, 'Library', 'Application Support', 'DoBuilder');
    }
  }
  final appData = _trimmed(env['APPDATA']);
  if (appData != null) {
    return p.join(appData, 'DoBuilder');
  }
  final home = _trimmed(env['USERPROFILE']) ?? _trimmed(env['HOME']);
  if (home != null) {
    return p.join(home, '.do_builder');
  }
  return p.join(Directory.current.path, 'DoBuilder');
}

/// 解析数据目录：显式 override → `config.json` 的 `dataDirectory` → 根目录下 `data`。
Future<Directory> resolveDoBuilderDataDirectory({
  String? override,
  Map<String, String>? environment,
  String? platform,
}) async {
  final explicit = _trimmed(override);
  if (explicit != null) {
    return Directory(p.normalize(p.absolute(explicit)));
  }
  final root = resolveDoBuilderRoot(
    environment: environment,
    platform: platform,
  );
  final config = File(p.join(root, 'config.json'));
  if (await config.exists()) {
    try {
      final decoded = jsonDecode(await config.readAsString());
      if (decoded is Map) {
        final configured = _trimmed('${decoded['dataDirectory'] ?? ''}');
        if (configured != null) {
          return Directory(p.normalize(p.absolute(configured)));
        }
      }
    } on FormatException {
      // 配置损坏按默认目录走，与主力端行为一致。
    } on FileSystemException {
      // 没权限读配置也不阻塞 CLI，退回默认目录。
    }
  }
  return Directory(p.join(root, 'data'));
}

String? _trimmed(Object? value) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? null : text;
}
