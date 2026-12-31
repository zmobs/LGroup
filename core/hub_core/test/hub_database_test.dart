import 'dart:io';

import 'package:lgroup_hub_core/hub_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late HubPaths paths;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('hub_db_');
    paths = HubPaths(temp.path);
  });

  tearDown(() {
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('新库创建全部表并启用 WAL', () {
    final db = HubDatabase.open(paths.databaseFile);
    addTearDown(db.close);
    expect(db.schemaVersion, kHubSchemaVersion);
    expect(db.readMeta('schema_version'), '$kHubSchemaVersion');
    final rows = db.raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final tables = rows.map((row) => row['name'] as String).toSet();
    expect(
      tables,
      containsAll(<String>[
        'hub_meta',
        'trusted_peers',
        'devices',
        'topics',
        'topic_terminals',
        'topic_app_sessions',
        'topic_handoffs',
        'topic_name_history',
        'messages',
        'runs',
        'run_steps',
        'tasks',
        'task_events',
        'confirmations',
        'attachments',
        'command_dedupe',
        'backup_outbox',
        'backup_state',
        'hub_memory',
        'hub_read_state',
        'hub_bots',
      ]),
    );
    final journal = db.raw.select('PRAGMA journal_mode');
    expect((journal.first['journal_mode'] as String).toLowerCase(), 'wal');
  });

  test('消息 local_seq 自增且 id 唯一，索引覆盖分页', () {
    final db = HubDatabase.open(paths.databaseFile);
    addTearDown(db.close);
    void insert(String id, String topic) {
      db.raw.execute(
        'INSERT INTO messages (id, topic_id, sender_id, created_at, updated_at) '
        'VALUES (?, ?, ?, ?, ?)',
        <Object?>[id, topic, 'ui', 1, 1],
      );
    }

    insert('msg_1', 'topic_a');
    insert('msg_2', 'topic_a');
    insert('msg_3', 'topic_b');
    final seqs = db.raw
        .select('SELECT id, local_seq FROM messages ORDER BY local_seq')
        .map((row) => row['local_seq'] as int)
        .toList();
    expect(seqs, <int>[1, 2, 3]);
    expect(
      () => insert('msg_1', 'topic_a'),
      throwsA(anything),
      reason: '消息 id 必须终身唯一（客户端乐观 ID 幂等键）',
    );
    final indexes = db.raw
        .select("SELECT name FROM sqlite_master WHERE type = 'index'")
        .map((row) => row['name'] as String)
        .toSet();
    expect(
      indexes,
      containsAll(<String>[
        'idx_messages_topic_seq',
        'idx_messages_room_seq',
        'idx_tasks_bot',
        'idx_command_dedupe_created',
      ]),
    );
  });

  test('身份初始化幂等且 primary_terminal_id 不被覆盖', () {
    final db = HubDatabase.open(paths.databaseFile);
    final first = db.ensureIdentity(primaryTerminalId: 'term_1', nowMs: 1000);
    expect(first.hubId, startsWith('hub_'));
    expect(first.hubId.length, 4 + 32);
    expect(first.primaryTerminalId, 'term_1');
    expect(first.epoch, 1);
    expect(first.createdAt, 1000);

    final second = db.ensureIdentity(primaryTerminalId: 'term_2', nowMs: 2000);
    expect(second.hubId, first.hubId);
    expect(second.primaryTerminalId, 'term_1');
    expect(second.createdAt, 1000);
    db.close();

    final reopened = HubDatabase.open(paths.databaseFile);
    addTearDown(reopened.close);
    expect(reopened.schemaVersion, kHubSchemaVersion);
    final third = reopened.ensureIdentity(nowMs: 3000);
    expect(third.hubId, first.hubId);
    expect(third.primaryTerminalId, 'term_1');
    expect(third.epoch, 1);
    expect(third.createdAt, 1000);
  });

  test('拒绝打开更高版本的 schema', () {
    final db = HubDatabase.open(paths.databaseFile);
    db.raw.userVersion = kHubSchemaVersion + 1;
    db.close();
    expect(
      () => HubDatabase.open(paths.databaseFile),
      throwsA(
        isA<HubDatabaseException>().having(
          (HubDatabaseException e) => e.code,
          'code',
          'schema_too_new',
        ),
      ),
    );
  });

  test('迁移失败回滚当前版本且不留下半截表', () {
    final badMigrations = <HubMigration>[
      kHubMigrations.first,
      const HubMigration(
        version: 2,
        description: '坏迁移：第二条语句失败',
        statements: <String>[
          'CREATE TABLE should_rollback (id TEXT)',
          'NOT VALID SQL',
        ],
      ),
    ];
    expect(
      () => HubDatabase.open(paths.databaseFile, migrations: badMigrations),
      throwsA(
        isA<HubDatabaseException>().having(
          (HubDatabaseException e) => e.code,
          'code',
          'migration_failed',
        ),
      ),
    );
    final db = HubDatabase.open(
      paths.databaseFile,
      migrations: <HubMigration>[kHubMigrations.first],
    );
    addTearDown(db.close);
    expect(db.schemaVersion, 1);
    final rows = db.raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'should_rollback'",
    );
    expect(rows, isEmpty);
  });

  test('v1 数据库升级到最新版本时保留既有数据并新增后续表', () {
    final v1 = HubDatabase.open(
      paths.databaseFile,
      migrations: <HubMigration>[kHubMigrations.first],
    );
    v1.ensureIdentity(primaryTerminalId: 'term_v1', nowMs: 1000);
    v1.raw.execute(
      'INSERT INTO messages (id, room, sender_id, text, created_at, updated_at) '
      "VALUES ('msg_v1', 'lobby', 'ui', '旧消息', 1, 1)",
    );
    v1.close();

    final upgraded = HubDatabase.open(paths.databaseFile);
    addTearDown(upgraded.close);
    expect(upgraded.schemaVersion, kHubSchemaVersion);
    expect(upgraded.readMeta('schema_version'), '$kHubSchemaVersion');
    expect(upgraded.readMeta('primary_terminal_id'), 'term_v1');
    expect(
      upgraded.raw.select('SELECT text FROM messages WHERE id = ?', <Object?>[
        'msg_v1',
      ]).first['text'],
      '旧消息',
    );
    final tables = upgraded.raw
        .select("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((row) => row['name'] as String)
        .toSet();
    expect(
      tables,
      containsAll(<String>[
        'hub_memory',
        'hub_read_state',
        'hub_bots',
        'task_interactions',
        'task_artifacts',
        'task_input_deliveries',
      ]),
    );
  });

  test('非连续迁移版本被拒绝', () {
    expect(
      () => HubDatabase.open(
        paths.databaseFile,
        migrations: const <HubMigration>[
          HubMigration(version: 2, description: '缺 v1', statements: <String>[]),
        ],
      ),
      throwsA(
        isA<HubDatabaseException>().having(
          (HubDatabaseException e) => e.code,
          'code',
          'bad_migrations',
        ),
      ),
    );
  });

  test('事务与嵌套 SAVEPOINT 回滚', () {
    final db = HubDatabase.open(paths.databaseFile);
    addTearDown(db.close);
    expect(
      () => db.transaction(() {
        db.writeMeta('outer', 'x');
        throw StateError('boom');
      }),
      throwsStateError,
    );
    expect(db.readMeta('outer'), isNull);

    db.transaction(() {
      db.writeMeta('outer', 'kept');
      try {
        db.transaction(() {
          db.writeMeta('inner', 'drop');
          throw StateError('inner');
        });
      } on StateError {
        // 预期：内层回滚不影响外层。
      }
      db.writeMeta('after', 'yes');
    });
    expect(db.readMeta('outer'), 'kept');
    expect(db.readMeta('inner'), isNull);
    expect(db.readMeta('after'), 'yes');
  });

  test('附件内容寻址路径与 hex 校验', () {
    final sha = 'ab' * 32;
    final file = paths.attachmentFile(sha);
    expect(
      p.equals(
        file.path,
        p.join(paths.hubDirectory.path, 'attachments', 'ab', sha),
      ),
      isTrue,
    );
    expect(() => paths.attachmentFile('XYZ'), throwsArgumentError);
    expect(() => paths.attachmentFile('ab' * 31), throwsArgumentError);
  });

  test('HubPaths 默认数据目录与目录准备', () {
    expect(HubPaths.defaultDataDirectory(), isNotEmpty);
    expect(p.basename(HubPaths.defaults().hubDirectory.path), 'hub');
    paths.ensureCreated();
    expect(paths.hubDirectory.existsSync(), isTrue);
    expect(paths.attachmentsDirectory.existsSync(), isTrue);
    expect(paths.logsDirectory.existsSync(), isTrue);
  });
}
