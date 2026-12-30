import 'package:path/path.dart' as p;

import '../../models/backup_models.dart';
import 'backup_provider.dart';
import 'local_directory_provider.dart';

/// 本地磁盘目录供应商：把备份镜像到本机/外接磁盘目录。
class LocalDirectoryProviderDriver extends BackupProviderDriver {
  LocalDirectoryProviderDriver();

  static const BackupProviderDescriptor _descriptor = BackupProviderDescriptor(
    kind: 'local',
    displayName: '本地目录',
    description: '备份到本机或移动硬盘上的目录，可同时添加多个。',
    iconKey: 'folder',
    supportsQuota: true,
    isLocalDirectory: true,
    multipleInstances: true,
    fields: [
      BackupProviderField(
        key: 'path',
        label: '备份目录',
        hint: '选择可写入的本地目录',
        kind: BackupProviderFieldKind.directory,
      ),
      BackupProviderField(
        key: 'capacityLimitBytes',
        label: '容量上限（GB）',
        hint: '可留空，默认使用所在磁盘总容量',
        required: false,
        kind: BackupProviderFieldKind.capacityLimit,
      ),
    ],
  );

  @override
  BackupProviderDescriptor get descriptor => _descriptor;

  @override
  bool isConfigured(BackupDestinationConfig destination) => destination.hasPath;

  @override
  bool isConnected(BackupDestinationConfig destination) => destination.hasPath;

  @override
  BackupProvider create(BackupProviderContext context) {
    final path = context.destination.path;
    if (path == null || path.trim().isEmpty) {
      throw const BackupException('本地备份目录尚未配置');
    }
    return LocalDirectoryBackupProvider(
      path,
      capacityLimitBytes: context.destination.capacityLimitBytes,
    );
  }

  @override
  String defaultName(BackupDestinationConfig destination) {
    final path = destination.path ?? '';
    final folder = p.basename(p.normalize(path));
    return folder.isEmpty || folder == '.' ? '本地目录' : '本地目录 · $folder';
  }
}
