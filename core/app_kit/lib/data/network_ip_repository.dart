import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../models/public_ip_record.dart';

/// 公网 IP 查看记录存放在独立的本地 SQLite 文件中。
///
/// 该文件不参与云备份，只跟随本机数据目录保存。
class NetworkIpRepository {
  NetworkIpRepository({
    required Directory dataDirectory,
    DatabaseFactory? factory,
  }) : _databaseFile = File(p.join(dataDirectory.path, fileName)),
       _factory = factory ?? databaseFactory;

  static const String fileName = 'network_ip_history.db';
  static const int maxRecords = 200;

  final File _databaseFile;
  final DatabaseFactory _factory;

  Database? _database;
  Future<Database>? _opening;

  Future<Database> _open() {
    final database = _database;
    if (database != null && database.isOpen) {
      return Future.value(database);
    }
    return _opening ??= _openInternal();
  }

  Future<Database> _openInternal() async {
    try {
      await _databaseFile.parent.create(recursive: true);
      final database = await _factory.openDatabase(
        _databaseFile.path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE IF NOT EXISTS public_ip_records (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                ip TEXT NOT NULL,
                location TEXT,
                isp TEXT,
                source TEXT NOT NULL,
                recorded_at INTEGER NOT NULL
              )
            ''');
            await db.execute('''
              CREATE INDEX IF NOT EXISTS idx_public_ip_recorded_at
              ON public_ip_records (recorded_at DESC, id DESC)
            ''');
          },
        ),
      );
      _database = database;
      return database;
    } finally {
      _opening = null;
    }
  }

  Future<PublicIpRecord> record({
    required String ip,
    required String source,
    String? location,
    String? isp,
    DateTime? recordedAt,
  }) async {
    final database = await _open();
    final time = recordedAt ?? DateTime.now();
    final id = await database.insert('public_ip_records', {
      'ip': ip,
      'location': location,
      'isp': isp,
      'source': source,
      'recorded_at': time.millisecondsSinceEpoch,
    });
    await _prune(database);
    return PublicIpRecord(
      id: id,
      ip: ip,
      location: location,
      isp: isp,
      source: source,
      recordedAt: time,
    );
  }

  Future<List<PublicIpRecord>> list() async {
    final database = await _open();
    final rows = await database.query(
      'public_ip_records',
      orderBy: 'recorded_at DESC, id DESC',
      limit: maxRecords,
    );
    return rows.map(PublicIpRecord.fromMap).toList(growable: false);
  }

  Future<void> clear() async {
    final database = await _open();
    await database.delete('public_ip_records');
  }

  Future<void> _prune(Database database) async {
    await database.rawDelete(
      'DELETE FROM public_ip_records WHERE id NOT IN ('
      'SELECT id FROM public_ip_records '
      'ORDER BY recorded_at DESC, id DESC LIMIT ?)',
      [maxRecords],
    );
  }

  Future<void> close() async {
    final opening = _opening;
    if (opening != null) {
      try {
        await opening;
      } catch (error, stackTrace) {
        AppLogger.instance.warn(
          'NetworkIpRepository',
          '等待数据库打开失败，跳过关闭：${_databaseFile.path}',
          error: error,
          stackTrace: stackTrace,
        );
        // 打开失败时无需继续关闭。
      }
    }
    final database = _database;
    _database = null;
    if (database != null && database.isOpen) {
      await database.close();
    }
  }
}
