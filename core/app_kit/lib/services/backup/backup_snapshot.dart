import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../models/backup_models.dart';

/// 密码库在数据目录与备份中的固定文件名。
const String backupDatabaseKey = 'do_builder.db';

/// 读取密码库的完整字节。
///
/// 数据库连接可用时优先走 SQLCipher 一致性快照，避免直接复制正在写入的
/// 主文件拿到半页数据。
Future<Uint8List> readDatabaseBytes({
  required Directory dataDirectory,
  required Database? database,
  required String masterPassword,
}) async {
  final file = File(p.join(dataDirectory.path, backupDatabaseKey));
  if (!await file.exists()) {
    throw const BackupException('本地密码库不存在，无法备份');
  }
  if (database != null && database.isOpen) {
    final snapshot = await snapshotDatabase(database, masterPassword);
    if (snapshot == null) {
      throw const BackupException('无法创建密码库一致性快照');
    }
    return snapshot;
  }
  return file.readAsBytes();
}

/// 用 SQLite 的 `VACUUM INTO` 给内部数据库做一致性快照。
///
/// 提醒服务、日记页或播放器可能正持有同一个库；直接复制主文件在写入过程中
/// 可能拿到半页数据，这里让 SQLite 自己生成完整副本，失败时再退回普通读取。
/// 日记元数据库与音乐曲库库（music.db）都走这条路径。
Future<Uint8List> readSqliteSnapshot(String path) async {
  Directory? temp;
  try {
    temp = await Directory.systemTemp.createTemp('do_builder_db_snapshot_');
    final target = File(p.join(temp.path, p.basename(path)));
    final db = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      await db.execute('VACUUM INTO ${sqlString(target.path)}');
    } finally {
      await db.close();
    }
    return await target.readAsBytes();
  } catch (_) {
    return File(path).readAsBytes();
  } finally {
    try {
      if (temp != null && await temp.exists()) {
        await temp.delete(recursive: true);
      }
    } catch (_) {
      // 临时文件稍后由系统清理。
    }
  }
}

Future<Uint8List?> snapshotDatabase(
  Database database,
  String masterPassword,
) async {
  final temp = await Directory.systemTemp.createTemp('do_builder_db_snapshot_');
  final target = File(p.join(temp.path, backupDatabaseKey));
  try {
    await database.execute(
      'ATTACH DATABASE ${sqlString(target.path)} '
      'AS snapshot KEY ${sqlString(masterPassword)}',
    );
    try {
      await database.execute("SELECT sqlcipher_export('snapshot')");
    } finally {
      await database.execute('DETACH DATABASE snapshot');
    }
    return await target.readAsBytes();
  } catch (_) {
    return null;
  } finally {
    try {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    } catch (_) {
      // 文件句柄可能稍后才释放，临时目录留待系统清理。
    }
  }
}

String sqlString(String value) {
  return "'${value.replaceAll("'", "''")}'";
}
