import 'dart:io';

import 'package:path/path.dart' as p;

/// 主终端 Hub 的数据目录布局：`<数据目录>/hub/`。
///
/// `<数据目录>` 与桌面主程序的数据目录一致（默认 `%APPDATA%/DoBuilder/data`、
/// macOS `~/Library/Application Support/DoBuilder/data`、其他 `~/.do_builder/data`），
/// 可用 `--data-dir` 覆盖。所有 daemon/客户端/测试都只通过这里拼路径。
class HubPaths {
  HubPaths(String dataDirectory)
    : dataDirectory = Directory(p.normalize(p.absolute(dataDirectory)));

  /// 按桌面主程序默认规则解析数据目录（不读 config.json，避免 daemon 依赖 Flutter 层）。
  factory HubPaths.defaults() => HubPaths(defaultDataDirectory());

  final Directory dataDirectory;

  static const String hubDirectoryName = 'hub';
  static const String databaseFileName = 'hub.db';
  static const String endpointFileName = 'hub.endpoint.json';
  static const String lockFileName = 'hub.lock';
  static const String portFileName = 'hub.port';
  static const String tokenFileName = 'hub.token';
  static const String logFileName = 'hub.log';
  static const String llmConfigFileName = 'llm.json';
  static const String identityFileName = 'identity.json';
  static const String backupKeyFileName = 'backup.key.json';

  static String defaultDataDirectory() {
    final env = Platform.environment;
    if (Platform.isMacOS) {
      final home = env['HOME'];
      if (home != null && home.trim().isNotEmpty) {
        return p.join(
          home,
          'Library',
          'Application Support',
          'DoBuilder',
          'data',
        );
      }
    }
    final appData = env['APPDATA'];
    if (appData != null && appData.trim().isNotEmpty) {
      return p.join(appData, 'DoBuilder', 'data');
    }
    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home != null && home.trim().isNotEmpty) {
      return p.join(home, '.do_builder', 'data');
    }
    return p.join(Directory.current.path, 'DoBuilder', 'data');
  }

  Directory get hubDirectory =>
      Directory(p.join(dataDirectory.path, hubDirectoryName));

  File get databaseFile => File(p.join(hubDirectory.path, databaseFileName));

  /// 附件内容寻址仓根：`attachments/<sha256[0:2]>/<sha256>`。
  Directory get attachmentsDirectory =>
      Directory(p.join(hubDirectory.path, 'attachments'));

  Directory get logsDirectory => Directory(p.join(hubDirectory.path, 'logs'));

  File get logFile => File(p.join(logsDirectory.path, logFileName));

  File get lockFile => File(p.join(hubDirectory.path, lockFileName));

  File get endpointFile => File(p.join(hubDirectory.path, endpointFileName));

  /// 兼容约定的端口提示文件，内容与 endpoint JSON 里的 `port` 一致。
  File get portFile => File(p.join(hubDirectory.path, portFileName));

  File get tokenFile => File(p.join(hubDirectory.path, tokenFileName));

  /// 模型服务配置（含 API Key，非 Windows 权限 0600；不进 `hub.db`）。
  File get llmConfigFile => File(p.join(hubDirectory.path, llmConfigFileName));

  /// 主终端长期设备密钥（Ed25519/X25519 种子，非 Windows 权限 0600）。
  File get identityFile => File(p.join(hubDirectory.path, identityFileName));

  /// 可选加密备份的本地密钥文件（AES-256-GCM 密钥，非 Windows 权限 0600）。
  File get backupKeyFile => File(p.join(hubDirectory.path, backupKeyFileName));

  /// 内容寻址附件路径：`attachments/<sha256[0:2]>/<sha256>`。
  File attachmentFile(String sha256) {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
      throw ArgumentError.value(sha256, 'sha256', '必须是 64 位小写 hex');
    }
    return File(
      p.join(attachmentsDirectory.path, sha256.substring(0, 2), sha256),
    );
  }

  void ensureCreated() {
    hubDirectory.createSync(recursive: true);
    attachmentsDirectory.createSync(recursive: true);
    logsDirectory.createSync(recursive: true);
  }
}
