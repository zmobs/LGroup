import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 密码凭据的分组与自定义选项（key-value）测试。
void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  test('分组与选项在 toMap / fromMap 往返后保持一致', () {
    const options = [
      PasswordOption(key: 'api_token', value: 'tok-1'),
      PasswordOption(key: 'api_base', value: 'https://book.example'),
    ];
    final entry = PasswordEntry(
      title: 'BookSite',
      username: 'laizu',
      password: 'secret',
      notes: '',
      group: '网站',
      options: options,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 2),
    );

    final restored = PasswordEntry.fromMap(entry.toMap());
    expect(restored.group, '网站');
    expect(restored.options, hasLength(2));
    expect(restored.options[0].key, 'api_token');
    expect(restored.options[0].value, 'tok-1');
    expect(restored.options[1].value, 'https://book.example');
  });

  test('密钥项保留多行内容，且 CLI 开放标记只显式序列化', () {
    const pem =
        '-----BEGIN RSA PRIVATE KEY-----\n'
        'MIIEowIBAAKCAQEA\r\n'
        '-----END RSA PRIVATE KEY-----';
    const options = [
      PasswordOption(
        key: 'private_key',
        value: pem,
        secret: true,
        cliReadable: true,
      ),
      PasswordOption(key: 'api_token', value: 'tok-1'),
    ];
    final entry = PasswordEntry(
      title: 'GitHub App',
      username: 'LGroup2',
      password: '',
      notes: '',
      options: options,
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );

    final restored = PasswordEntry.fromMap(entry.toMap());
    expect(restored.options[0].secret, isTrue);
    expect(restored.options[0].cliReadable, isTrue);
    expect(restored.options[0].value, pem);
    expect(restored.options[1].secret, isFalse);
    expect(restored.options[1].cliReadable, isFalse);

    // 旧的 external 字段可以读入但不再序列化，也不会自动迁移成 cliReadable。
    final legacy = PasswordOption.fromJson(<String, Object?>{
      'key': 'api_token',
      'value': 'tok-1',
      'external': true,
    });
    expect(legacy.toJson(), isNot(contains('external')));
    expect(legacy.cliReadable, isFalse);

    // 普通选项不写 secret / cliReadable 键，JSON 与旧版保持一致。
    final plain = const PasswordOption(
      key: 'api_token',
      value: 'tok-1',
    ).toJson();
    expect(plain, isNot(contains('secret')));
    expect(plain, isNot(contains('cliReadable')));
  });

  test('文件夹挂载作为 folder 类型选项持久化，残留字段不生效', () {
    final option = PasswordOption.folder('vf_123');
    expect(option.isFolder, isTrue);
    expect(option.key, PasswordOption.folderKey);
    expect(option.value, 'vf_123');
    expect(option.toJson()['type'], 'folder');
    expect(option.toJson(), isNot(contains('secret')));
    expect(option.toJson(), isNot(contains('cliReadable')));

    final parsed = PasswordOption.fromJson(<String, Object?>{
      'key': 'folder',
      'value': 'vf_123',
      'type': 'folder',
      'secret': true,
      'cliReadable': true,
    });
    expect(parsed.isFolder, isTrue);
    expect(parsed.secret, isFalse);
    expect(parsed.cliReadable, isFalse);

    final entry = PasswordEntry(
      title: '生产服务器',
      username: 'root',
      password: '',
      notes: '',
      options: [PasswordOption.folder('vf_123')],
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
    );
    final restored = PasswordEntry.fromMap(entry.toMap());
    expect(restored.folderId, 'vf_123');
    expect(restored.hasFolder, isTrue);
    expect(restored.options.single.type, PasswordOptionType.folder);
  });

  test('密钥文本规范化：CRLF 统一成 LF、去掉 BOM 与首尾空白', () {
    expect(normalizeSecretText('a\r\nb\rc'), 'a\nb\nc');
    expect(
      normalizeSecretText('\uFEFF  -----BEGIN X-----\n'),
      '-----BEGIN X-----',
    );
    expect(normalizeSecretText('   \n  '), '');
  });

  test('被截断的 PEM 在保存前就能识别出来', () {
    expect(secretTextIssue(''), isNull);
    expect(secretTextIssue('普通文本，不是 PEM'), isNull);
    expect(
      secretTextIssue(
        '-----BEGIN RSA PRIVATE KEY-----\nMIIEow\n-----END RSA PRIVATE KEY-----',
      ),
      isNull,
    );

    // 只复制到 BEGIN 与正文，缺 END：下载/复制中断的典型形态。
    final truncated = secretTextIssue(
      '-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA',
    );
    expect(truncated, contains('缺少'));

    expect(
      secretTextIssue(
        '-----BEGIN RSA PRIVATE KEY-----\n-----END RSA PRIVATE KEY-----',
      ),
      contains('为空'),
    );
  });

  test('非法 options 文本与缺列旧行都回退为空', () {
    expect(parsePasswordOptions(''), isEmpty);
    expect(parsePasswordOptions('not-json'), isEmpty);
    expect(parsePasswordOptions('42'), isEmpty);

    // 旧备份恢复出的行没有 group_name / options 键，不能崩。
    final legacy = PasswordEntry.fromMap(<String, Object?>{
      'id': 1,
      'title': '旧库行',
      'username': '',
      'password': '',
      'notes': '',
      'phone': '',
      'email': '',
      'website': '',
      'created_at': 0,
      'updated_at': 0,
    });
    expect(legacy.group, '');
    expect(legacy.options, isEmpty);
  });

  test('仓库把分组与选项写进 schema，分组名与选项 key 都可搜索', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);
    await repository.insert(
      PasswordEntry(
        title: 'BookSite',
        username: 'laizu',
        password: 'secret',
        notes: '',
        group: '网站',
        options: const [PasswordOption(key: 'api_token', value: 'tok-1')],
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );

    final all = await repository.list();
    expect(all, hasLength(1));
    expect(all.single.group, '网站');
    expect(all.single.options.single.value, 'tok-1');

    final byId = await repository.findById(all.single.id!);
    expect(byId, isNotNull);
    expect(byId!.title, 'BookSite');
    expect(await repository.findById(9999), isNull);

    // 选项 key 参与搜索。
    expect(await repository.list(query: 'api_token'), hasLength(1));
    // 分组名参与搜索。
    expect(await repository.list(query: '网站'), hasLength(1));

    // 更新分组：只改分组字段，不动更新时间以外的内容。
    await repository.update(all.single.copyWith(group: '云服务'));
    final updated = await repository.list();
    expect(updated.single.group, '云服务');
    expect(updated.single.options.single.key, 'api_token');
  });

  test('分组改名与删除按整组生效，不受列表过滤结果影响', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);
    for (final account in ['laizu', 'second']) {
      await repository.insert(
        PasswordEntry(
          title: 'BookSite',
          username: account,
          password: 'secret',
          notes: '',
          group: '网站',
          createdAt: DateTime(2026, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
        ),
      );
    }

    // 搜索只命中一部分时，改名仍要覆盖整组（页面拿到的只是子集）。
    expect(await repository.list(query: 'laizu'), hasLength(1));
    await repository.moveGroup(from: '网站', to: '云服务');
    expect(
      (await repository.list()).every((entry) => entry.group == '云服务'),
      isTrue,
    );

    // 空串目标 = 移入未分组。
    await repository.moveGroup(from: '云服务', to: '');
    expect(
      (await repository.list()).every((entry) => entry.group.isEmpty),
      isTrue,
    );
  });

  test('createSchema 给缺列的旧表补 group_name / options', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute('''
      CREATE TABLE password_entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        title TEXT NOT NULL,
        username TEXT NOT NULL DEFAULT '',
        password TEXT NOT NULL DEFAULT '',
        notes TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
      )
    ''');

    await AppDatabase.createSchema(db);

    final columns = await db.rawQuery('PRAGMA table_info(password_entries)');
    final names = columns.map((row) => row['name'] as String).toSet();
    expect(names, containsAll(<String>['group_name', 'options']));
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    expect(tables.map((row) => row['name']), contains('vault_groups'));
  });

  test('空分组可持久新建、重命名与删除，重名会被拒绝', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    final repository = PasswordRepository(db);

    await repository.createGroup('工作');
    await repository.createGroup('临时');
    expect(await repository.groupNames(), unorderedEquals(['工作', '临时']));
    // 空分组没有凭据，仍要留在目录里。
    expect(await repository.list(), isEmpty);
    await expectLater(repository.createGroup('工作'), throwsA(isA<Exception>()));

    await repository.moveGroup(from: '临时', to: '项目');
    expect(await repository.groupNames(), unorderedEquals(['工作', '项目']));

    await repository.moveGroup(from: '项目', to: '');
    expect(await repository.groupNames(), ['工作']);
  });

  test('历史分组只写在凭据上时也能出现在分组目录里', () async {
    final db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await AppDatabase.createSchema(db);
    await db.execute('DELETE FROM vault_groups');
    final repository = PasswordRepository(db);
    await repository.insert(
      PasswordEntry(
        title: 'GitHub',
        username: 'octocat',
        password: 'secret',
        notes: '',
        group: '旧分组',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      ),
    );

    expect(await repository.groupNames(), ['旧分组']);
    await repository.moveGroup(from: '旧分组', to: '新分组');
    expect(await repository.groupNames(), ['新分组']);
    expect((await repository.list()).single.group, '新分组');
  });
}
