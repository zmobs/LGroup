import 'dart:io';

import 'package:path/path.dart' as p;

import 'control_endpoint.dart';

/// 环境变量名：指到默认实例之外的另一套目录（与 `--config-dir` 等价）。
const String kConfigDirEnvVar = 'DOBUILDER_AGENT_CONFIG_DIR';

/// 环境变量名：在基础目录下再分一层 `instances/<name>`。
const String kInstanceEnvVar = 'DOBUILDER_AGENT_INSTANCE';

/// 旧 Windows 默认目录（`%USERPROFILE%\.dobuilder-agent`）。
const String kLegacyWindowsConfigDirectoryName = '.dobuilder-agent';

/// 迁移完成标记：避免每次启动都重复复制。
const String kLegacyMigrationMarker = '.migrated-from-legacy';

/// 实例名只允许小写字母、数字与 `.` `_` `-`：
/// 它要进目录名、launchd label 与 systemd 单元名，不能有空格、大写或路径分隔符。
final RegExp _instancePattern = RegExp(r'^[a-z0-9][a-z0-9._-]{0,31}$');

/// 一个分身实例的目录布局。
///
/// ```text
/// <base>/                          # --config-dir / DOBUILDER_AGENT_CONFIG_DIR
///   config.json                    # 默认实例（未指定 instance）
///   credentials.json
///   runtime/
///     projects.json
///     runs/<runId>/
///     workspaces/<runId>/          # 脚本的默认工作目录（沙盒）
///   instances/
///     <name>/                      # --instance / DOBUILDER_AGENT_INSTANCE
///       config.json
///       credentials.json
///       runtime/...
/// ```
///
/// 为什么要单独一层 instance：launchd label 与 systemd 单元默认都是单例，
/// 同一台机器想跑两个分身（不同账号/房间）时只能手工 `--config-dir`，socket、
/// 日志、安装脚本都没有实例维度，容易互相覆盖。把实例名变成一等参数后，
/// CLI、Flutter 分身与控制面探测都能推导出同一个目录与 `worker.sock`。
class AgentInstance {
  const AgentInstance({required this.baseDirectory, required this.name});

  /// 基础目录（`--config-dir` / 环境变量 / 平台默认）。
  final Directory baseDirectory;

  /// 实例名；空串表示默认实例，目录就是 [baseDirectory] 本身。
  final String name;

  bool get isNamed => name.isNotEmpty;

  /// 这个实例的根目录：默认实例 = 基础目录，命名实例 = `<base>/instances/<name>`。
  Directory get root => isNamed
      ? Directory(p.join(baseDirectory.path, 'instances', name))
      : baseDirectory;

  /// 控制面 socket 的默认位置（Unix；环境变量覆盖由调用方处理）。
  File get socketFile => File(p.join(root.path, kControlSocketFileName));

  /// 控制面端口文件的默认位置（Windows 回环 TCP）。
  File get portFile => File(p.join(root.path, kControlPortFileName));

  /// 按平台给出的默认控制面标记路径（socket 文件或端口文件）。
  ///
  /// 环境变量覆盖（`DOBUILDER_AGENT_CONTROL_ENDPOINT`）由调用方处理，
  /// 这里只负责「实例目录 + 平台」这一层。
  String controlMarkerPath({String? platform}) =>
      defaultControlMarkerPath(root, platform: platform);

  /// 供日志/`status` 展示的名字。
  String get label => isNamed ? name : 'default';

  @override
  String toString() => '${root.path}（实例 $label）';
}

/// 默认数据目录；可用 `DOBUILDER_AGENT_CONFIG_DIR` 覆盖。
///
/// - Linux：`/var/lib/dobuilder-agent`
/// - Windows：`%LOCALAPPDATA%\DoBuilderAgent`（首次启动从旧点目录一次性迁移）
/// - macOS：`~/.dobuilder-agent`
Directory defaultConfigDirectory({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final custom = env[kConfigDirEnvVar]?.trim() ?? '';
  if (custom.isNotEmpty) {
    return Directory(custom);
  }
  if (Platform.isLinux) {
    return Directory('/var/lib/dobuilder-agent');
  }
  if (Platform.isWindows) {
    final localAppData = (env['LOCALAPPDATA'] ?? '').trim();
    if (localAppData.isNotEmpty) {
      final target = Directory(p.join(localAppData, 'DoBuilderAgent'));
      _migrateLegacyWindowsDirectory(target, env);
      return target;
    }
  }
  final home = env['HOME'] ?? env['USERPROFILE'] ?? '.';
  return Directory(p.join(home, '.dobuilder-agent'));
}

/// 解析本进程要用的实例。
///
/// 优先级：显式参数 > 环境变量 > 平台默认目录。`--config-dir` 语义不变
/// （它就是基础目录），`--instance` 只是在它下面再分一层，因此老部署完全不受影响：
/// 不带 `--instance` 时根目录与以前一模一样。
///
/// 实例名非法时抛 [FormatException]，由 CLI 统一转成参数错误。
AgentInstance resolveAgentInstance({
  Map<String, String>? environment,
  String? configDirectory,
  String? instance,
}) {
  final env = environment ?? Platform.environment;
  final explicitBase = _firstNonEmpty(<String?>[
    configDirectory,
    env[kConfigDirEnvVar],
  ]);
  final base = explicitBase == null
      ? defaultConfigDirectory(environment: env)
      : Directory(explicitBase);
  final name = _firstNonEmpty(<String?>[instance, env[kInstanceEnvVar]]) ?? '';
  if (name.isEmpty) {
    return AgentInstance(baseDirectory: base, name: '');
  }
  if (!_instancePattern.hasMatch(name)) {
    throw FormatException('实例名不合法：$name（只允许小写字母、数字与 . _ -，最长 32 位）');
  }
  return AgentInstance(baseDirectory: base, name: name);
}

String? _firstNonEmpty(List<String?> values) {
  for (final value in values) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      return trimmed;
    }
  }
  return null;
}

/// 把旧点目录一次性复制到新目录；不删除旧目录，失败只放弃迁移。
///
/// 只在「新目录不存在」时执行，避免覆盖用户已经在新目录写下的凭据。
void _migrateLegacyWindowsDirectory(Directory target, Map<String, String> env) {
  final home = (env['USERPROFILE'] ?? '').trim();
  if (home.isEmpty) {
    return;
  }
  final legacy = Directory(p.join(home, kLegacyWindowsConfigDirectoryName));
  if (!legacy.existsSync() || target.existsSync()) {
    return;
  }
  try {
    _copyDirectorySync(legacy, target);
    File(p.join(target.path, kLegacyMigrationMarker))
        .writeAsStringSync('source=${legacy.path}\n', flush: true);
  } on FileSystemException {
    // 权限/占用问题：保持旧目录不动，daemon 仍可用 --config-dir 指回去。
  }
}

void _copyDirectorySync(Directory source, Directory target) {
  target.createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final name = p.basename(entity.path);
    // 控制面 socket 是进程间句柄，复制过来没有意义。
    if (name.endsWith('.sock')) {
      continue;
    }
    final destination = p.join(target.path, name);
    if (entity is Directory) {
      _copyDirectorySync(entity, Directory(destination));
    } else if (entity is File) {
      entity.copySync(destination);
    }
  }
}
