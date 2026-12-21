import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../data/backup_store.dart';
import '../../models/backup_models.dart';

/// 备份配置与同步状态的内存副本，以及它们到磁盘的读写。
///
/// 业务编排（启用/停用、同步、通知）仍由 `BackupService` 负责，这里只保证
/// 配置状态有唯一归属，避免服务里同时散落 `config`、`state` 和持久化调用。
class BackupConfigStore {
  BackupConfigStore(this._store);

  factory BackupConfigStore.forDataDirectory(Directory dataDirectory) {
    return BackupConfigStore(BackupStore(dataDirectory));
  }

  final BackupStore _store;

  BackupConfig config = const BackupConfig();
  BackupState state = BackupState();

  Future<void> load({Database? database}) async {
    if (database != null) {
      await _store.migrateLegacy(database);
    }
    config = await _store.loadConfig();
    state = await _store.loadState();
  }

  Future<void> saveConfig() => _store.saveConfig(config);

  Future<void> saveState() => _store.saveState(state);

  Future<void> clearState() => _store.clearState();
}
