import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/vault_actions.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Database db;
  late PasswordRepository repository;

  setUp(() async {
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
  });

  tearDown(() async {
    VaultCredentialScope.instance.detach();
    await db.close();
  });

  PluginInvocationContext context(String pluginId) {
    return PluginInvocationContext(
      pluginId: pluginId,
      dataDirectory: Directory.systemTemp,
      permissions: const <String>{'vault'},
    );
  }

  test('未解锁时 status 返回未解锁，其余动作返回 vault_locked', () async {
    final status = await const VaultStatusHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{},
    );
    expect(status.ok, isTrue);
    expect(status.state['unlocked'], isFalse);

    final list = await const VaultEntriesListHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{},
    );
    expect(list.ok, isFalse);
    expect(list.code, 'vault_locked');
  });

  test('插件只能读写自己名下条目，密钥项默认打码', () async {
    VaultCredentialScope.instance.attach(repository);
    final now = DateTime.now();
    final userEntryId = await repository.insert(
      PasswordEntry(
        title: '用户自己的账号',
        username: 'me',
        password: 'p',
        notes: '',
        createdAt: now,
        updatedAt: now,
      ),
    );

    final saved = await const VaultEntrySaveHandler().invoke(
      context('com.example.a'),
      <String, Object?>{
        'title': 'Prod SSH',
        'username': 'deploy',
        'website': '10.0.0.10:22',
        'group': '服务器',
        'options': <Object?>[
          <String, Object?>{
            'key': 'identityFile',
            'value': '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----',
            'secret': true,
          },
          <String, Object?>{'key': 'port', 'value': '22'},
        ],
      },
    );
    expect(saved.ok, isTrue);
    final entry = saved.state['entry'] as Map;
    final id = entry['id'] as int;
    expect(entry['title'], 'Prod SSH');

    final masked = await const VaultEntryGetHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id},
    );
    expect(masked.ok, isTrue);
    final maskedOptions = ((masked.state['entry'] as Map)['options'] as List)
        .cast<Map>();
    expect(maskedOptions[0]['value'], '');
    expect(maskedOptions[0]['hidden'], isTrue);
    expect(maskedOptions[1]['value'], '22');

    final plain = await const VaultEntryGetHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id, 'includeSecrets': true},
    );
    expect(plain.ok, isTrue);
    final plainOptions = ((plain.state['entry'] as Map)['options'] as List)
        .cast<Map>();
    expect(plainOptions[0]['value'], contains('BEGIN OPENSSH PRIVATE KEY'));

    final list = await const VaultEntriesListHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{},
    );
    expect(list.ok, isTrue);
    final entries = (list.state['entries'] as List).cast<Map>();
    expect(entries, hasLength(1));
    expect(entries.single['id'], id);

    final otherGet = await const VaultEntryGetHandler().invoke(
      context('com.example.b'),
      <String, Object?>{'id': id},
    );
    expect(otherGet.ok, isFalse);
    expect(otherGet.code, 'not_found');

    final userGet = await const VaultEntryGetHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': userEntryId},
    );
    expect(userGet.ok, isFalse);
    expect(userGet.code, 'not_found');

    final otherDelete = await const VaultEntryDeleteHandler().invoke(
      context('com.example.b'),
      <String, Object?>{'id': id},
    );
    expect(otherDelete.ok, isFalse);
    expect(otherDelete.code, 'not_found');

    final updated = await const VaultEntrySaveHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id, 'notes': '更新备注'},
    );
    expect(updated.ok, isTrue);
    final updatedEntry = (await repository.findById(id))!;
    expect(updatedEntry.notes, '更新备注');
    expect(updatedEntry.password, '');
    expect(updatedEntry.ownerPlugin, 'com.example.a');

    final deleted = await const VaultEntryDeleteHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id},
    );
    expect(deleted.ok, isTrue);
    expect(await repository.findById(id), isNull);
  });

  test('保存时拒绝截断的 PEM 密钥项', () async {
    VaultCredentialScope.instance.attach(repository);
    final result = await const VaultEntrySaveHandler().invoke(
      context('com.example.a'),
      <String, Object?>{
        'title': 'Bad Key',
        'options': <Object?>[
          <String, Object?>{
            'key': 'identityFile',
            'value': '-----BEGIN OPENSSH PRIVATE KEY-----\nabc',
            'secret': true,
          },
        ],
      },
    );
    expect(result.ok, isFalse);
    expect(result.code, 'bad_params');
  });
}
