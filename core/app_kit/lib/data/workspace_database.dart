import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';

/// 宿主拥有的明文工作库连接租约；`close()` 只释放自己那一份引用。
class WorkspaceLease {
  WorkspaceLease._(this._state, this.database);

  final _WorkspaceConnection _state;
  final Database database;

  bool _closed = false;

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await WorkspaceDatabase.instance._release(_state);
  }
}

class _WorkspaceConnection {
  _WorkspaceConnection(this.path);

  final String path;
  Database? database;
  Future<Database>? opening;
  int refs = 0;
  Future<void> queue = Future<void>.value();
}

/// 携带领域 schema 版本与迁移入口的建库请求。
class WorkspaceDomainRequest {
  const WorkspaceDomainRequest({
    required this.directory,
    required this.domain,
    required this.version,
    required this.onCreate,
    required this.onUpgrade,
    this.legacyFile,
    this.openLegacy,
    this.legacyTableRenames = const <String, String>{},
  });

  final Directory directory;
  final String domain;
  final int version;
  final Future<void> Function(DatabaseExecutor db) onCreate;
  final Future<void> Function(
    DatabaseExecutor db,
    int oldVersion,
    int newVersion,
  )
  onUpgrade;
  final File? legacyFile;
  final Future<Database?> Function(File legacyFile)? openLegacy;
  final Map<String, String> legacyTableRenames;
}

/// 宿主级明文工作库：`<数据目录>/workspace.db`。
///
/// 日记索引、资料库、相册、任务记录与网络 IP 历史共用这一个**不加密**库；
/// 它与保险箱的 `do_builder.db` 完全分离，不依赖解锁，也不由任何业务模块独占。
/// 文件的打开/关闭、各领域 schema 版本（记录在 `workspace_meta`）、旧分库一次性
/// 导入与并发串行化都在这里统一处理。
class WorkspaceDatabase {
  WorkspaceDatabase._();

  static final WorkspaceDatabase instance = WorkspaceDatabase._();

  static const String fileName = 'workspace.db';
  static const String metaTable = 'workspace_meta';

  static final Map<String, _WorkspaceConnection> _connections =
      <String, _WorkspaceConnection>{};

  /// 领域目录（`diary/`、`library/`、`album/`）归并到其上级数据目录。
  static Directory resolveRoot(Directory directory) {
    final base = p.basename(directory.path).toLowerCase();
    if (base == 'diary' || base == 'library' || base == 'album') {
      return directory.parent;
    }
    return directory;
  }

  static File fileFor(Directory directory) {
    return File(p.join(resolveRoot(directory).path, fileName));
  }

  Future<WorkspaceLease> acquire(WorkspaceDomainRequest request) async {
    final root = resolveRoot(request.directory);
    await root.create(recursive: true);
    final path = p.normalize(p.absolute(p.join(root.path, fileName)));
    final state = _connections.putIfAbsent(
      path,
      () => _WorkspaceConnection(path),
    );
    state.refs++;
    try {
      final database = await _openConnection(state);
      await _ensureDomain(state, database, request);
      return WorkspaceLease._(state, database);
    } catch (error) {
      state.refs--;
      if (state.refs <= 0 && state.database != null) {
        await _dispose(state);
      }
      rethrow;
    }
  }

  /// 恢复备份 / 切换数据目录前释放所有工作库连接。
  Future<void> closeAll() async {
    final states = _connections.values.toList();
    _connections.clear();
    for (final state in states) {
      state.refs = 0;
      final database = state.database;
      state.database = null;
      state.opening = null;
      if (database != null && database.isOpen) {
        await database.close();
      }
    }
  }

  Future<void> _release(_WorkspaceConnection state) async {
    state.refs--;
    if (state.refs <= 0) {
      await _dispose(state);
    }
  }

  Future<void> _dispose(_WorkspaceConnection state) async {
    _connections.remove(state.path);
    final database = state.database;
    state.database = null;
    state.opening = null;
    state.refs = 0;
    if (database != null && database.isOpen) {
      await database.close();
    }
  }

  Future<Database> _openConnection(_WorkspaceConnection state) async {
    final existing = state.database;
    if (existing != null && existing.isOpen) {
      return existing;
    }
    final opening = state.opening;
    if (opening != null) {
      return opening;
    }
    final future = _openInternal(state);
    state.opening = future;
    try {
      final database = await future;
      state.database = database;
      return database;
    } finally {
      state.opening = null;
    }
  }

  Future<Database> _openInternal(_WorkspaceConnection state) async {
    return databaseFactory.openDatabase(
      state.path,
      options: OpenDatabaseOptions(
        version: 1,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        },
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE IF NOT EXISTS $metaTable (
              key   TEXT PRIMARY KEY,
              value TEXT NOT NULL
            )
          ''');
        },
      ),
    );
  }

  Future<void> _ensureDomain(
    _WorkspaceConnection state,
    Database database,
    WorkspaceDomainRequest request,
  ) {
    final completer = Completer<void>();
    state.queue = state.queue.then((_) async {
      try {
        await _runDomainEnsure(database, request);
        completer.complete();
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<void> _runDomainEnsure(
    Database database,
    WorkspaceDomainRequest request,
  ) async {
    final key = '${request.domain}_schema_version';
    final current = await _readVersion(database, key);
    if (current != null && current >= request.version) {
      return;
    }

    Database? legacy;
    if (current == null) {
      final legacyFile = request.legacyFile;
      final openLegacy = request.openLegacy;
      if (legacyFile != null &&
          openLegacy != null &&
          await legacyFile.exists()) {
        try {
          legacy = await openLegacy(legacyFile);
        } catch (error, stackTrace) {
          AppLogger.instance.warn(
            'WorkspaceDB',
            '旧分库导入前迁移失败，按新库建表：${legacyFile.path}',
            error: error,
            stackTrace: stackTrace,
          );
          legacy = null;
        }
      }
    }

    try {
      await database.transaction((txn) async {
        if (current == null || current <= 0) {
          await request.onCreate(txn);
          if (legacy != null) {
            await _copyLegacyTables(txn, legacy, request.legacyTableRenames);
          }
        } else {
          await request.onUpgrade(txn, current, request.version);
        }
        await txn.insert(metaTable, <String, Object?>{
          'key': key,
          'value': '${request.version}',
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });
    } finally {
      if (legacy != null) {
        try {
          await legacy.close();
        } catch (_) {
          // 旧分库连接关闭失败不影响新库。
        }
      }
    }
  }

  Future<int?> _readVersion(Database database, String key) async {
    final rows = await database.query(
      metaTable,
      columns: <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>[key],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return int.tryParse('${rows.first['value'] ?? ''}');
  }

  Future<void> _copyLegacyTables(
    DatabaseExecutor target,
    Database legacy,
    Map<String, String> renames,
  ) async {
    final tables = await legacy.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%'",
    );
    for (final row in tables) {
      final legacyName = row['name'] as String? ?? '';
      if (legacyName.isEmpty || legacyName == metaTable) {
        continue;
      }
      final targetName = renames[legacyName] ?? legacyName;
      final targetExists = await target.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        <Object?>[targetName],
      );
      if (targetExists.isEmpty) {
        continue;
      }
      final legacyColumns = await legacy.rawQuery(
        'PRAGMA table_info("$legacyName")',
      );
      final targetColumns = await target.rawQuery(
        'PRAGMA table_info("$targetName")',
      );
      final targetNames = <String>{
        for (final column in targetColumns) '${column['name']}',
      };
      final columns = <String>[
        for (final column in legacyColumns)
          if (targetNames.contains('${column['name']}')) '${column['name']}',
      ];
      if (columns.isEmpty) {
        continue;
      }
      final rows = await legacy.query(legacyName);
      if (rows.isEmpty) {
        continue;
      }
      final batch = target.batch();
      for (final data in rows) {
        batch.insert(targetName, <String, Object?>{
          for (final column in columns) column: data[column],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    }
  }
}
