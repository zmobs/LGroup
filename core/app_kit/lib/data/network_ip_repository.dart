import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../models/public_ip_record.dart';
import 'workspace_database.dart';

/// 公网 IP 查看记录：落在宿主明文工作库 `workspace.db` 的 `public_ip_records` 表。
///
/// 不参与云备份，只跟随本机数据目录保存。
class NetworkIpRepository {
  NetworkIpRepository({required Directory dataDirectory})
    : _dataDirectory = dataDirectory;

  static const String fileName = 'network_ip_history.db';
  static const int maxRecords = 200;

  final Directory _dataDirectory;

  Database? _database;
  WorkspaceLease? _lease;
  Future<WorkspaceLease>? _opening;

  Future<Database> _open() async {
    final database = _database;
    if (database != null && database.isOpen) {
      return database;
    }
    final lease = await (_opening ??= _openInternal());
    _database = lease.database;
    return lease.database;
  }

  Future<WorkspaceLease> _openInternal() async {
    try {
      await _dataDirectory.create(recursive: true);
      final lease = await WorkspaceDatabase.instance.acquire(
        WorkspaceDomainRequest(
          directory: _dataDirectory,
          domain: 'network_ip',
          version: 1,
          onCreate: _createSchema,
          onUpgrade: (db, oldVersion, newVersion) async {},
          legacyFile: File(p.join(_dataDirectory.path, fileName)),
          openLegacy: _openLegacy,
        ),
      );
      _lease = lease;
      return lease;
    } finally {
      _opening = null;
    }
  }

  static Future<void> _createSchema(DatabaseExecutor db) async {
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
  }

  static Future<Database?> _openLegacy(File legacyFile) async {
    if (!await legacyFile.exists()) {
      return null;
    }
    return openDatabase(
      legacyFile.path,
      version: 1,
      onCreate: (db, version) async {
        await _createSchema(db);
      },
    );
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
          '等待数据库打开失败，跳过关闭：${_dataDirectory.path}',
          error: error,
          stackTrace: stackTrace,
        );
        // 打开失败时无需继续关闭。
      }
    }
    final lease = _lease;
    _lease = null;
    _database = null;
    await lease?.close();
  }
}
