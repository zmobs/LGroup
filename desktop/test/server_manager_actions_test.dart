import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/data/app_database.dart';
import 'package:lgroup_app_kit/data/password_repository.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/server_manager_actions.dart';
import 'package:lgroup_app_kit/services/plugins/vault_actions.dart';
import 'package:lgroup_app_kit/services/vault/vault_credential_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  late Directory dataDirectory;
  late Database db;
  late PasswordRepository repository;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('server_manager_');
    db = await databaseFactory.openDatabase(inMemoryDatabasePath);
    await AppDatabase.createSchema(db);
    repository = PasswordRepository(db);
    VaultCredentialScope.instance.attach(repository);
  });

  tearDown(() async {
    VaultCredentialScope.instance.detach();
    await db.close();
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  PluginInvocationContext context([String pluginId = kServerManagerPluginId]) {
    return PluginInvocationContext(
      pluginId: pluginId,
      dataDirectory: dataDirectory,
      permissions: const <String>{'vault', 'files'},
    );
  }

  test('env 返回 state.env，且拒绝其他插件调用', () async {
    final set = await const ServerManagerConfigSetHandler().invoke(
      context(),
      <String, Object?>{'host': '10.0.0.10', 'user': 'deploy', 'port': 22},
    );
    expect(set.ok, isTrue);

    final handler = ServerManagerEnvHandler(
      runner: (executable, arguments) async => ProcessResult(
        1,
        0,
        jsonEncode(<String, Object?>{
          'ok': true,
          'data': <String, Object?>{'hostname': 'srv1', 'apps': 2},
        }),
        '',
      ),
    );
    final result = await handler.invoke(context(), const <String, Object?>{});
    expect(result.ok, isTrue);
    expect((result.state['env'] as Map)['hostname'], 'srv1');

    final forbidden = await handler.invoke(
      context('com.example.other'),
      const <String, Object?>{},
    );
    expect(forbidden.ok, isFalse);
    expect(forbidden.code, 'forbidden');
  });

  test('config.set 校验并写入保险箱，私钥存为密钥项', () async {
    final handler = const ServerManagerConfigSetHandler();
    const pem =
        '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n'
        '-----END OPENSSH PRIVATE KEY-----';
    final result = await handler.invoke(context(), <String, Object?>{
      'host': '10.0.0.10',
      'port': 2222,
      'user': 'deploy',
      'remoteBinary': '/usr/local/bin/server-manager',
      'privateKey': pem,
    });
    expect(result.ok, isTrue);
    final entries = await repository.list();
    expect(entries, hasLength(1));
    final entry = entries.single;
    expect(entry.ownerPlugin, kServerManagerPluginId);
    expect(
      entry.options.any((o) => o.key == 'host' && o.value == '10.0.0.10'),
      isTrue,
    );
    expect(
      entry.options.any(
        (o) =>
            o.key == 'privateKey' &&
            o.secret &&
            o.value.contains('BEGIN OPENSSH'),
      ),
      isTrue,
    );

    final bad = await handler.invoke(context(), <String, Object?>{
      'host': '10.0.0.10',
      'port': 70000,
      'user': 'deploy',
    });
    expect(bad.ok, isFalse);
  });

  test('PEM 私钥执行 SSH 时临时落盘，结束即删除；配置未落盘明文到文件', () async {
    const pem =
        '-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n'
        '-----END OPENSSH PRIVATE KEY-----';
    await const ServerManagerConfigSetHandler().invoke(
      context(),
      <String, Object?>{
        'host': '10.0.0.10',
        'user': 'deploy',
        'privateKey': pem,
      },
    );
    String? keyPathSeen;
    String? keyContentSeen;
    final handler = ServerManagerPingHandler(
      runner: (executable, arguments) async {
        final index = arguments.indexOf('-i');
        if (index >= 0 && index + 1 < arguments.length) {
          keyPathSeen = arguments[index + 1];
          final file = File(keyPathSeen!);
          if (file.existsSync()) {
            keyContentSeen = file.readAsStringSync();
          }
        }
        return ProcessResult(
          1,
          0,
          jsonEncode(<String, Object?>{'ok': true, 'version': '1.2.3'}),
          '',
        );
      },
    );
    final result = await handler.invoke(context(), const <String, Object?>{});
    expect(result.ok, isTrue);
    expect(keyPathSeen, isNotNull);
    expect(keyContentSeen, contains('BEGIN OPENSSH PRIVATE KEY'));
    expect(File(keyPathSeen!).existsSync(), isFalse);
    expect(
      File('${dataDirectory.path}/server_manager/config.json').existsSync(),
      isFalse,
    );
  });

  test('vault 锁定时返回 vault_locked，未配置时返回 not_configured', () async {
    VaultCredentialScope.instance.detach();
    final locked = await const ServerManagerConfigGetHandler().invoke(
      context(),
      const <String, Object?>{},
    );
    expect(locked.ok, isFalse);
    expect(locked.code, 'vault_locked');

    VaultCredentialScope.instance.attach(repository);
    final handler = ServerManagerDeployHandler(
      runner: (executable, arguments) async =>
          ProcessResult(1, 1, '', 'should not run'),
    );
    final notConfigured = await handler.invoke(context(), <String, Object?>{
      'id': 'billing',
      'version': '1.2.0',
    });
    expect(notConfigured.ok, isFalse);
    expect(notConfigured.code, 'not_configured');
  });

  test('多服务器按 entryId 选择配置，deploy 传 id/version 给 client', () async {
    final saver = const VaultEntrySaveHandler();
    final savedA = await saver.invoke(context(), <String, Object?>{
      'title': 'srv-a',
      'username': 'deploy',
      'website': '10.0.0.10',
      'options': <Object?>[
        <String, Object?>{'key': 'host', 'value': '10.0.0.10'},
        <String, Object?>{'key': 'port', 'value': '22'},
        <String, Object?>{'key': 'user', 'value': 'deploy'},
      ],
    });
    expect(savedA.ok, isTrue);
    final savedB = await saver.invoke(context(), <String, Object?>{
      'title': 'srv-b',
      'username': 'deploy',
      'website': '10.0.0.20',
      'options': <Object?>[
        <String, Object?>{'key': 'host', 'value': '10.0.0.20'},
        <String, Object?>{'key': 'port', 'value': '22'},
        <String, Object?>{'key': 'user', 'value': 'deploy'},
      ],
    });
    expect(savedB.ok, isTrue);
    final entries = await repository.list();
    expect(entries, hasLength(2));
    final srvB = entries.firstWhere((e) => e.title == 'srv-b');

    final handler = ServerManagerDeployHandler(
      runner: (executable, arguments) async {
        expect(arguments, contains('deploy@10.0.0.20'));
        return ProcessResult(
          1,
          0,
          jsonEncode(<String, Object?>{'ok': true, 'id': 'billing'}),
          '',
        );
      },
    );
    final result = await handler.invoke(context(), <String, Object?>{
      'entryId': srvB.id,
      'id': 'billing',
      'version': '1.2.0',
    });
    expect(result.ok, isTrue);
    expect((result.state['last'] as Map)['id'], 'billing');
  });
}
