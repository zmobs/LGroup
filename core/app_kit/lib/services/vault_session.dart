import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../data/password_repository.dart';
import 'backup/backup_service.dart';
import 'vault/vault_folder_service.dart';

/// 一次解锁会话持有的全部资源。
///
/// 把数据库、密码仓库、备份服务与托管文件夹聚合在一起，避免组合根维护多个
/// nullable 字段时出现「只置空了一部分」的状态。
class VaultSession {
  VaultSession({
    required this.database,
    required this.passwordRepository,
    required this.backupService,
    required this.masterPassword,
    required this.vaultFolderService,
  });

  final Database database;
  final PasswordRepository passwordRepository;
  final BackupService backupService;
  final String masterPassword;
  final VaultFolderService vaultFolderService;

  Future<void> dispose() async {
    await vaultFolderService.shutdown();
    vaultFolderService.dispose();
    backupService.dispose();
    if (database.isOpen) {
      await database.close();
    }
  }
}
