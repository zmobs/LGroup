import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'ctl_protocol.dart';

/// 与 AppConfig.defaultDataDirectory 的默认值保持一致。
Directory defaultCtlDataDirectory({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isMacOS) {
    final home = env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory(
        p.join(home, 'Library', 'Application Support', 'DoBuilder', 'data'),
      );
    }
  }
  final appData = env['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory(p.join(appData, 'DoBuilder', 'data'));
  }
  final home = env['USERPROFILE'] ?? env['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory(p.join(home, '.do_builder', 'data'));
  }
  return Directory(p.join(Directory.current.path, 'DoBuilder', 'data'));
}

/// 与 AppConfig.rootDirectory 的默认值保持一致。
Directory defaultCtlConfigRoot({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  if (Platform.isMacOS) {
    final home = env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return Directory(
        p.join(home, 'Library', 'Application Support', 'DoBuilder'),
      );
    }
  }
  final appData = env['APPDATA'];
  if (appData != null && appData.trim().isNotEmpty) {
    return Directory(p.join(appData, 'DoBuilder'));
  }
  final home = env['USERPROFILE'] ?? env['HOME'];
  if (home != null && home.trim().isNotEmpty) {
    return Directory(p.join(home, '.do_builder'));
  }
  return Directory(p.join(Directory.current.path, 'DoBuilder'));
}

/// 数据目录解析，顺序与既有 CLI 约定一致：
/// `--data-dir` → `DOBUILDER_DATA_DIR` → `config.json` 的 `dataDirectory` → 默认 `data/`。
Directory resolveCtlDataDirectory({
  String? explicit,
  Map<String, String>? environment,
}) {
  final env = environment ?? Platform.environment;
  if (explicit != null && explicit.trim().isNotEmpty) {
    return Directory(_expandHome(explicit.trim(), env));
  }
  final fromEnv = env['DOBUILDER_DATA_DIR'];
  if (fromEnv != null && fromEnv.trim().isNotEmpty) {
    return Directory(_expandHome(fromEnv.trim(), env));
  }
  final root = defaultCtlConfigRoot(environment: env);
  final configFile = File(p.join(root.path, 'config.json'));
  try {
    if (configFile.existsSync()) {
      final decoded = jsonDecode(configFile.readAsStringSync());
      if (decoded is Map) {
        final value = decoded['dataDirectory'];
        if (value is String && value.trim().isNotEmpty) {
          return Directory(_expandHome(value.trim(), env));
        }
      }
    }
  } on Object {
    // 配置读不出来时回落默认数据目录。
  }
  return Directory(p.join(root.path, 'data'));
}

String _expandHome(String value, Map<String, String> env) {
  if (value == '~' || value.startsWith('~/') || value.startsWith(r'~\')) {
    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return p.join(home, value.length > 1 ? value.substring(2) : '');
    }
  }
  return value;
}

/// 读取数据目录里的端点文件；`--endpoint-file` 可覆盖。
File resolveCtlEndpointFile({
  required Directory dataDirectory,
  String? endpointFileOverride,
}) {
  if (endpointFileOverride != null && endpointFileOverride.trim().isNotEmpty) {
    return File(endpointFileOverride.trim());
  }
  return ctlEndpointFileForDataDirectory(dataDirectory);
}

/// 解析 `--since` / `--until`：支持相对时长（`30s`/`10m`/`2h`/`1d`）与 ISO8601 时间。
DateTime parseCtlTimeBoundary(String raw, {DateTime? now}) {
  final text = raw.trim();
  if (text.isEmpty) {
    throw const CtlException(CtlErrorCodes.usage, '时间参数不能为空');
  }
  final relative = RegExp(r'^(\d+)([smhd])$').firstMatch(text.toLowerCase());
  if (relative != null) {
    final value = int.parse(relative.group(1)!);
    final origin = now ?? DateTime.now();
    return switch (relative.group(2)!) {
      's' => origin.subtract(Duration(seconds: value)),
      'm' => origin.subtract(Duration(minutes: value)),
      'h' => origin.subtract(Duration(hours: value)),
      _ => origin.subtract(Duration(days: value)),
    };
  }
  final parsed = DateTime.tryParse(text);
  if (parsed != null) {
    return parsed.toLocal();
  }
  throw CtlException(
    CtlErrorCodes.usage,
    '无法识别的时间：$text（示例：10m 或 2026-12-27T10:00:00）',
  );
}
