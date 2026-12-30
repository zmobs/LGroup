import 'dart:typed_data';

import '../../models/backup_models.dart';

class RemoteBackupFile {
  const RemoteBackupFile({
    required this.name,
    required this.path,
    required this.size,
    required this.modifiedAt,
    this.id,
    this.isDirectory = false,
  });

  final String name;
  final String path;
  final int size;
  final DateTime modifiedAt;
  final int? id;
  final bool isDirectory;
}

/// 一个备份位置的数据面接口。
///
/// 所有备份供应商（本地目录、百度网盘、腾讯 COS……）都只通过这个接口
/// 参与同步、恢复与回收站流程，核心服务不感知具体厂商。
abstract class BackupProvider {
  String get remoteRoot;

  String get diaryRoot;

  String get trashRoot;

  Future<void> ensureFolders();

  Future<void> ensureDirectory(String path);

  Future<String> uploadBytes({
    required Uint8List bytes,
    required String remotePath,
  });

  Future<List<RemoteBackupFile>> listFiles(String directoryPath);

  /// 递归列出目录下的所有文件（不含目录本身）。
  Future<List<RemoteBackupFile>> listTree(String directoryPath);

  Future<Uint8List> downloadBackup(RemoteBackupFile file);

  Future<void> movePath({required String from, required String to});

  Future<void> deletePaths(List<String> paths);

  /// 查询网盘容量；不支持这种能力的备份位置返回 null。
  Future<BackupQuota?> fetchQuota();
}

/// 供应商配置表单字段的输入类型。
enum BackupProviderFieldKind {
  text,

  /// 本地目录：输入框只读，通过目录选择器选路径。
  directory,

  /// 容量上限（GB）：可选，留空表示使用磁盘总容量；提交时换算成字节。
  capacityLimit,
}

/// 供应商配置表单里的一个字段描述。
///
/// UI 只根据描述渲染输入框，不再按供应商写死表单。
class BackupProviderField {
  const BackupProviderField({
    required this.key,
    required this.label,
    this.hint = '',
    this.secret = false,
    this.required = true,
    this.kind = BackupProviderFieldKind.text,
  });

  final String key;
  final String label;
  final String hint;

  /// 敏感字段（密钥/令牌），落盘时加密，UI 默认隐藏。
  final bool secret;
  final bool required;
  final BackupProviderFieldKind kind;
}

/// 供应商能力描述（元数据）。
class BackupProviderDescriptor {
  const BackupProviderDescriptor({
    required this.kind,
    required this.displayName,
    this.description = '',
    this.iconKey = 'cloud',
    this.supportsQuota = false,
    this.requiresConnect = false,
    this.isLocalDirectory = false,
    this.multipleInstances = false,
    this.connectLabel = '连接',
    this.fields = const [],
  });

  /// 稳定标识，持久化在备份配置里，如 `baidu`、`local`、`tencent_cos`。
  final String kind;
  final String displayName;
  final String description;
  final String iconKey;
  final bool supportsQuota;

  /// 需要授权/校验连接（如 OAuth、密钥有效性校验）。
  final bool requiresConnect;

  /// 供应商是本地目录（支持目录选择、更换目录）。
  final bool isLocalDirectory;

  /// 是否允许同时添加多个实例。
  final bool multipleInstances;
  final String connectLabel;
  final List<BackupProviderField> fields;

  BackupDestinationKind get destinationKind => BackupDestinationKind(kind);
}

/// 供应商工厂与授权连接所需的上下文。
class BackupProviderContext {
  const BackupProviderContext({
    required this.destination,
    required this.config,
    required this.onConfigChanged,
    this.requestCode,
  });

  final BackupDestinationConfig destination;
  final BackupConfig config;
  final Future<void> Function(BackupConfig config) onConfigChanged;

  /// 授权连接时用于向用户索要授权码；非连接场景为 null。
  final BackupAuthorizationPrompt? requestCode;
}

/// 授权回调：传入授权地址，返回用户粘贴的授权码/回调串。
typedef BackupAuthorizationPrompt = Future<String?> Function(Uri uri);

/// 一个备份供应商的完整能力：描述、配置判定、授权连接与传输实现。
///
/// 新增备份源只需实现本接口并注册到 `BackupProviderRegistry`，
/// 不需要修改 `BackupService`、`RestoreService` 或界面。
abstract class BackupProviderDriver {
  BackupProviderDescriptor get descriptor;

  /// 配置是否完整可用（例如本地目录需要 path，百度需要应用信息）。
  bool isConfigured(BackupDestinationConfig destination);

  /// 是否可以开始传输（例如百度需要完成授权）。
  bool isConnected(BackupDestinationConfig destination);

  BackupProvider create(BackupProviderContext context);

  /// 执行授权/连接。不需要连接的供应商保持默认抛错即可。
  Future<void> connect(BackupProviderContext context) {
    throw BackupException('${descriptor.displayName} 不支持授权连接');
  }

  /// 断开连接并清理凭据，默认清空目标里的 secrets。
  BackupConfig disconnect(
    BackupConfig config,
    BackupDestinationConfig destination,
  ) {
    return config.updateDestination(
      destination.id,
      enabled: false,
      secrets: const <String, Object?>{},
      lastError: null,
    );
  }

  /// 目标在界面上的默认名称（未自定义名称时使用）。
  String defaultName(BackupDestinationConfig destination) =>
      descriptor.displayName;
}

/// 备份供应商注册表：`kind` 到驱动实现的唯一映射。
class BackupProviderRegistry {
  BackupProviderRegistry([Iterable<BackupProviderDriver> drivers = const []]) {
    for (final driver in drivers) {
      register(driver);
    }
  }

  final Map<String, BackupProviderDriver> _drivers =
      <String, BackupProviderDriver>{};

  void register(BackupProviderDriver driver) {
    _drivers[driver.descriptor.kind] = driver;
  }

  BackupProviderDriver? driverFor(String kind) => _drivers[kind];

  BackupProviderDriver? driverForDestination(
    BackupDestinationConfig destination,
  ) {
    return _drivers[destination.kind.id];
  }

  List<BackupProviderDriver> get drivers => List.unmodifiable(_drivers.values);

  List<BackupProviderDescriptor> get descriptors => [
    for (final driver in _drivers.values) driver.descriptor,
  ];

  bool hasKind(String kind) => _drivers.containsKey(kind);

  /// 当前所有已知供应商的目标类型。
  Set<BackupDestinationKind> get kinds => {
    for (final kind in _drivers.keys) BackupDestinationKind(kind),
  };
}
