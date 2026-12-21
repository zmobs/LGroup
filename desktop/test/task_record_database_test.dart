import 'dart:io';

import 'package:dobuilder_app_kit/data/task_record_database.dart';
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
}
