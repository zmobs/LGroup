import 'dart:io';

import 'package:lgroup_app_kit/data/task_record_database.dart';
import 'package:lgroup_app_kit/data/workspace_database.dart';
import 'package:lgroup_app_kit/models/task_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('旧库已含新列但版本号偏低时，升级保持幂等', () async {
    final directory = await Directory.systemTemp.createTemp('task_db_upgrade_');
    addTearDown(() => directory.delete(recursive: true));

    final file = File(p.join(directory.path, TaskRecordDatabase.fileName));
    final db = await databaseFactory.openDatabase(
      file.path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          // 模拟“列已经补过、user_version 却回退到 1”的库。
          await db.execute('''
            CREATE TABLE task_records (
              id TEXT PRIMARY KEY,
              started_at INTEGER,
              topic_id TEXT,
              topic_name TEXT,
              fingerprint TEXT,
              commit_hash TEXT,
              dirty INTEGER
            )
          ''');
          await db.execute(
            'CREATE INDEX idx_task_topic '
            'ON task_records(topic_id, started_at)',
          );
        },
      ),
    );
    await db.close();

    final store = TaskRecordDatabase(directory);
    expect(await store.loadAll(), isEmpty);
  });

  test('单个操作失败后队列不被毒化，后续读写仍能完成', () async {
    final directory = await Directory.systemTemp.createTemp('task_db_queue_');
    addTearDown(() => directory.delete(recursive: true));

    const timeout = Duration(seconds: 5);
    final store = TaskRecordDatabase(directory);
    expect(await store.loadAll().timeout(timeout), isEmpty);

    final workspaceFile = File(
      p.join(directory.path, WorkspaceDatabase.fileName),
    );

    // 删掉任务表但保留领域版本号，让后续操作在 action 内确定性失败。
    final broken = await databaseFactory.openDatabase(workspaceFile.path);
    await broken.execute('DROP TABLE task_records');
    await broken.close();

    await expectLater(
      store.loadAll().timeout(timeout),
      throwsA(isA<DatabaseException>()),
    );
    await expectLater(
      store.replaceAll(<TaskRecord>[]).timeout(timeout),
      throwsA(isA<DatabaseException>()),
    );

    // 清掉领域版本标记，下一次访问重新走 onCreate 建表，队列应恢复可用。
    final repaired = await databaseFactory.openDatabase(workspaceFile.path);
    await repaired.delete(
      WorkspaceDatabase.metaTable,
      where: 'key = ?',
      whereArgs: <Object?>['tasks_schema_version'],
    );
    await repaired.close();

    expect(await store.loadAll().timeout(timeout), isEmpty);

    final record = TaskRecord(
      id: 'record-1',
      source: TaskRecordSource.quickTool,
      label: '失败后仍可写',
      status: TaskStatus.succeeded,
      startedAt: DateTime.fromMillisecondsSinceEpoch(1000),
      finishedAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );
    await store.replaceAll(<TaskRecord>[record]).timeout(timeout);
    final records = await store.loadAll().timeout(timeout);
    expect(records, hasLength(1));
    expect(records.single.id, 'record-1');
    expect(records.single.label, '失败后仍可写');
  });
}
