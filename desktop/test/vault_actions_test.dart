import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/models/password_entry.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/services/plugins/vault_actions.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:lgroup_app_kit/services/vault/vault_plugin_keys.dart';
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

  test('插件存储动作按插件隔离，未解锁返回 vault_locked', () async {
    final locked = await const VaultStoreGetHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{'key': 'metadata'},
    );
    expect(locked.ok, isFalse);
    expect(locked.code, 'vault_locked');

    VaultCredentialScope.instance.attach(repository, database: db);

    final saved = await const VaultStoreSetHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{'key': 'metadata', 'value': '{"v":1}'},
    );
    expect(saved.ok, isTrue);

    final got = await const VaultStoreGetHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{'key': 'metadata'},
    );
    expect(got.ok, isTrue);
    expect(got.state['found'], isTrue);
    expect(got.state['value'], '{"v":1}');

    final listed = await const VaultStoreListHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{},
    );
    expect(listed.ok, isTrue);
    final entries = (listed.state['entries'] as List).cast<Map>();
    expect(entries, hasLength(1));
    expect(entries.single['key'], 'metadata');
    expect(entries.single.containsKey('value'), isFalse);

    final otherGet = await const VaultStoreGetHandler().invoke(
      context('com.example.b'),
      const <String, Object?>{'key': 'metadata'},
    );
    expect(otherGet.ok, isTrue);
    expect(otherGet.state['found'], isFalse);

    final tooLarge = await const VaultStoreSetHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'key': 'big', 'value': 'x' * (1024 * 1024 + 1)},
    );
    expect(tooLarge.ok, isFalse);
    expect(tooLarge.code, 'bad_params');

    final deleted = await const VaultStoreDeleteHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{'key': 'metadata'},
    );
    expect(deleted.ok, isTrue);
    expect(deleted.state['deleted'], isTrue);
  });

  test('身份依据动作只返回公钥与签名，私钥不出宿主，插件间隔离', () async {
    VaultCredentialScope.instance.attach(repository, database: db);

    final generated = await const VaultKeyGenerateHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{
        'label': '书单',
        'target': 'https://book.example.com:443',
        'targetKind': 'web',
        'requireConfirm': false,
      },
    );
    expect(generated.ok, isTrue);
    final key = generated.state['key'] as Map;
    final id = key['id'] as String;
    expect(key['label'], '书单');
    expect(key['publicKey'], isNotEmpty);
    expect(key['fingerprint'], isNotEmpty);
    expect(key.containsKey('privateKey'), isFalse);
    expect(key.values.any((v) => '$v'.contains('private')), isFalse);

    final list = await const VaultKeyListHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{},
    );
    expect(list.ok, isTrue);
    final keys = (list.state['keys'] as List).cast<Map>();
    expect(keys, hasLength(1));

    final otherList = await const VaultKeyListHandler().invoke(
      context('com.example.b'),
      const <String, Object?>{},
    );
    expect(otherList.ok, isTrue);
    expect((otherList.state['keys'] as List), isEmpty);

    final signed = await const VaultKeySignHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id, 'challenge': 'nonce-123'},
    );
    expect(signed.ok, isTrue);
    expect(signed.state['signature'], isNotEmpty);
    expect(signed.state['algorithm'], 'Ed25519');

    final otherSign = await const VaultKeySignHandler().invoke(
      context('com.example.b'),
      <String, Object?>{'id': id, 'challenge': 'nonce-123'},
    );
    expect(otherSign.ok, isFalse);
    expect(otherSign.code, 'not_found');

    final otherDelete = await const VaultKeyDeleteHandler().invoke(
      context('com.example.b'),
      <String, Object?>{'id': id},
    );
    expect(otherDelete.ok, isTrue);
    expect(otherDelete.state['deleted'], isFalse);

    final deleted = await const VaultKeyDeleteHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id},
    );
    expect(deleted.ok, isTrue);
    expect(deleted.state['deleted'], isTrue);
  });

  test('需要确认的身份依据在确认回调拒绝时不签名', () async {
    VaultCredentialScope.instance.attach(repository, database: db);
    final generated = await const VaultKeyGenerateHandler().invoke(
      context('com.example.a'),
      const <String, Object?>{
        'label': '桌面版',
        'target': 'desktop-app',
        'targetKind': 'app',
        'requireConfirm': true,
      },
    );
    expect(generated.ok, isTrue);
    final id = (generated.state['key'] as Map)['id'] as String;

    // 未注册确认回调：一律拒绝。
    final denied = await const VaultKeySignHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id, 'challenge': 'nonce'},
    );
    expect(denied.ok, isFalse);
    expect(denied.code, 'denied');

    addTearDown(VaultPluginKeyConfirmScope.clear);
    VaultPluginKeyConfirmScope.register((
      VaultPluginKey key,
      String challenge,
    ) async {
      expect(key.label, '桌面版');
      expect(challenge, 'nonce');
      return true;
    });
    final approved = await const VaultKeySignHandler().invoke(
      context('com.example.a'),
      <String, Object?>{'id': id, 'challenge': 'nonce'},
    );
    expect(approved.ok, isTrue);
  });
}
