import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../core/app_logger.dart';
import '../models/task_record.dart';
import 'workspace_database.dart';

/// 任务中心记录：落在宿主明文工作库 `workspace.db` 的 `task_records` 表。
///
/// 记录只是索引：主题/应用/发起人等维度按列存，不把大段内容塞进库里。
/// 每次操作只借一次工作库租约、用完即还，避免长期句柄卡住数据目录切换。
class TaskRecordDatabase {
  TaskRecordDatabase(this.directory);

  static const String fileName = 'tasks.db';
  static const int schemaVersion = 3;
  static const String legacyFileName = 'task_records.json';

  static bool _factoryReady = false;

  /// 测试注入用：任务库与旧 JSON 所在目录。
  final Directory directory;

  /// 所有读写串行执行，避免同一文件的并发打开互相加锁。
  Future<void> _queue = Future<void>.value();

  Future<List<TaskRecord>> loadAll() {
    return _enqueue((db) async {
      final rows = await db.query(
        'task_records',
        orderBy: 'started_at DESC, id DESC',
      );
      return rows.map(_recordFromRow).toList(growable: false);
    });
  }

  /// 用内存里的完整快照替换库里内容；记录数上限只有几百条，整表替换足够快，
  /// 也天然处理删除与顺序变化。
  Future<void> replaceAll(List<TaskRecord> records) {
    return _enqueue((db) async {
      await db.transaction((txn) async {
        await txn.delete('task_records');
        final batch = txn.batch();
        for (final record in records) {
          batch.insert(
            'task_records',
            _recordToRow(record),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
      });
    });
  }

  Future<T> _enqueue<T>(Future<T> Function(Database db) action) {
    final completer = Completer<T>();
    Future<void> run() => _runQueued(action, completer);
    _queue = _queue.then<void>(
      (_) => run(),
      onError: (Object _, StackTrace __) => run(),
    );
    return completer.future;
  }

  /// 串行执行一次操作：action 与租约关闭的异常都在这里收口，永不逃出队列链，
  /// 同时保证 [completer] 在任意路径下只完成一次。
  Future<void> _runQueued<T>(
    Future<T> Function(Database db) action,
    Completer<T> completer,
  ) async {
    WorkspaceLease? lease;
    try {
      await directory.create(recursive: true);
      _ensureFactory();
      lease = await WorkspaceDatabase.instance.acquire(
        WorkspaceDomainRequest(
          directory: directory,
          domain: 'tasks',
          version: schemaVersion,
          onCreate: _createSchema,
          onUpgrade: _upgradeSchema,
          legacyFile: File(p.join(directory.path, fileName)),
          openLegacy: _openLegacy,
        ),
      );
      final result = await action(lease.database);
      if (!completer.isCompleted) {
        completer.complete(result);
      }
    } catch (error, stackTrace) {
      _logSafely(
        () => AppLogger.instance.error(
          'TaskRecordDatabase',
          '任务记录数据库操作失败',
          error: error,
          stackTrace: stackTrace,
        ),
      );
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    } finally {
      try {
        await lease?.close();
      } catch (error, stackTrace) {
        _logSafely(
          () => AppLogger.instance.warn(
            'TaskRecordDatabase',
            '任务记录数据库租约关闭失败',
            error: error,
            stackTrace: stackTrace,
          ),
        );
      }
    }
  }

  static void _logSafely(void Function() log) {
    try {
      log();
    } catch (_) {
      // 日志本身异常也不能破坏串行队列。
    }
  }

  static Future<void> _createSchema(DatabaseExecutor database) async {
    await database.execute('''
      CREATE TABLE IF NOT EXISTS task_records (
        id TEXT PRIMARY KEY,
        source TEXT NOT NULL,
        status TEXT NOT NULL,
        label TEXT NOT NULL,
        detail TEXT NOT NULL DEFAULT '',
        started_at INTEGER NOT NULL,
        finished_at INTEGER,
        run_id TEXT,
        artifact_path TEXT,
        log_path TEXT,
        fingerprint TEXT,
        commit_hash TEXT,
        dirty INTEGER,
        progress_completed INTEGER,
        progress_total INTEGER,
        initiator_id TEXT,
        initiator_name TEXT,
        target_terminal_id TEXT,
        target_name TEXT,
        app_id TEXT,
        remote_task_id TEXT,
        result_preview TEXT,
        topic_id TEXT,
        topic_name TEXT
      )
    ''');
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_task_status '
      'ON task_records(status, started_at)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_task_remote ON task_records(remote_task_id)',
    );
    await database.execute(
      'CREATE INDEX IF NOT EXISTS idx_task_topic ON task_records(topic_id, started_at)',
    );
  }

  static Future<void> _upgradeSchema(
    DatabaseExecutor database,
    int oldVersion,
    int newVersion,
  ) async {
    // 老库补列必须幂等：历史上出现过 user_version 已回退、但列还在
    // 的库，直接 ALTER 会抛「duplicate column name」，导致任务记录
    // 一直写不进去。索引同理，统一用 IF NOT EXISTS。
    Future<void> addColumn(String name, String type) async {
      final columns = await database.rawQuery(
        'PRAGMA table_info(task_records)',
      );
      final exists = columns.any((row) => row['name'] == name);
      if (!exists) {
        await database.execute(
          'ALTER TABLE task_records ADD COLUMN $name $type',
        );
      }
    }

    // v1 → v2：协作主题字段。老库补列，不动已有记录。
    if (oldVersion < 2) {
      await addColumn('topic_id', 'TEXT');
      await addColumn('topic_name', 'TEXT');
      await database.execute(
        'CREATE INDEX IF NOT EXISTS idx_task_topic '
        'ON task_records(topic_id, started_at)',
      );
    }
    // v2 → v3：工程构建的源码依据（指纹 / commit / 是否脏）。
    if (oldVersion < 3) {
      await addColumn('fingerprint', 'TEXT');
      await addColumn('commit_hash', 'TEXT');
      await addColumn('dirty', 'INTEGER');
    }
  }

  static Future<Database?> _openLegacy(File legacyFile) async {
    if (!await legacyFile.exists()) {
      return null;
    }
    return databaseFactory.openDatabase(
      legacyFile.path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (database, version) async {
          await _createSchema(database);
        },
        onUpgrade: _upgradeSchema,
      ),
    );
  }

  static void _ensureFactory() {
    if (_factoryReady) {
      return;
    }
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    _factoryReady = true;
  }

  static Map<String, Object?> _recordToRow(TaskRecord record) {
    return <String, Object?>{
      'id': record.id,
      'source': record.source.id,
      'status': record.status.storageName,
      'label': record.label,
      'detail': record.detail,
      'started_at': record.startedAt.millisecondsSinceEpoch,
      'finished_at': record.finishedAt?.millisecondsSinceEpoch,
      'run_id': record.runId,
      'artifact_path': record.artifactPath,
      'log_path': record.logPath,
      'fingerprint': record.fingerprint,
      'commit_hash': record.commit,
      'dirty': switch (record.dirty) {
        true => 1,
        false => 0,
        null => null,
      },
      'progress_completed': record.progressCompleted,
      'progress_total': record.progressTotal,
      'initiator_id': record.initiatorId,
      'initiator_name': record.initiatorName,
      'target_terminal_id': record.targetTerminalId,
      'target_name': record.targetName,
      'app_id': record.appId,
      'remote_task_id': record.remoteTaskId,
      'result_preview': record.resultPreview,
      'topic_id': record.topicId,
      'topic_name': record.topicName,
    };
  }

  static TaskRecord _recordFromRow(Map<String, Object?> row) {
    final startedAt = row['started_at'];
    final finishedAt = row['finished_at'];
    return TaskRecord(
      id: '${row['id'] ?? ''}',
      source: TaskRecordSource.fromId(row['source']),
      status: TaskStatusX.fromStorage(row['status']),
      label: '${row['label'] ?? ''}',
      detail: '${row['detail'] ?? ''}',
      startedAt: startedAt is int
          ? DateTime.fromMillisecondsSinceEpoch(startedAt)
          : DateTime.now(),
      finishedAt: finishedAt is int
          ? DateTime.fromMillisecondsSinceEpoch(finishedAt)
          : null,
      runId: _nullableString(row['run_id']),
      artifactPath: _nullableString(row['artifact_path']),
      logPath: _nullableString(row['log_path']),
      fingerprint: _nullableString(row['fingerprint']),
      commit: _nullableString(row['commit_hash']),
      dirty: switch (row['dirty']) {
        final int value => value != 0,
        _ => null,
      },
      progressCompleted: row['progress_completed'] is int
          ? row['progress_completed'] as int
          : null,
      progressTotal: row['progress_total'] is int
          ? row['progress_total'] as int
          : null,
      initiatorId: _nullableString(row['initiator_id']),
      initiatorName: _nullableString(row['initiator_name']),
      targetTerminalId: _nullableString(row['target_terminal_id']),
      targetName: _nullableString(row['target_name']),
      appId: _nullableString(row['app_id']),
      remoteTaskId: _nullableString(row['remote_task_id']),
      resultPreview: _nullableString(row['result_preview']),
      topicId: _nullableString(row['topic_id']),
      topicName: _nullableString(row['topic_name']),
    );
  }

  static String? _nullableString(Object? value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
