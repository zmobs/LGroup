import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_action.dart';
import 'package:dobuilder_app_kit/services/plugins/server_manager_actions.dart';
import 'package:dobuilder_app_kit/services/server_manager/server_manager_config.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('server_manager_');
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  Future<void> writeConfig() async {
    await ServerManagerConfigStore(dataDirectory)
        .save(const ServerManagerConfig(host: '10.0.0.10', user: 'deploy'));
  }

  test('env 返回 state.env，且拒绝其他插件调用', () async {
    await writeConfig();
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
    final context = PluginInvocationContext(
      pluginId: kServerManagerPluginId,
      dataDirectory: dataDirectory,
    );
    final result = await handler.invoke(context, const <String, Object?>{});
    expect(result.ok, isTrue);
    expect((result.state['env'] as Map)['hostname'], 'srv1');

    final forbidden = await handler.invoke(
      PluginInvocationContext(
        pluginId: 'com.example.other',
        dataDirectory: dataDirectory,
      ),
      const <String, Object?>{},
    );
    expect(forbidden.ok, isFalse);
    expect(forbidden.code, 'forbidden');
  });

  test('config.set 校验并落盘', () async {
    final handler = ServerManagerConfigSetHandler();
    final context = PluginInvocationContext(
      pluginId: kServerManagerPluginId,
      dataDirectory: dataDirectory,
    );
    final result = await handler.invoke(context, <String, Object?>{
      'host': '10.0.0.10',
      'port': 2222,
      'user': 'deploy',
      'remoteBinary': '/usr/local/bin/server-manager',
    });
    expect(result.ok, isTrue);
    final saved = await ServerManagerConfigStore(dataDirectory).load();
    expect(saved.port, 2222);
    expect(saved.isConfigured, isTrue);

    final bad = await handler.invoke(context, <String, Object?>{
      'host': '10.0.0.10',
      'port': 70000,
      'user': 'deploy',
      'remoteBinary': '/usr/local/bin/server-manager',
    });
    expect(bad.ok, isFalse);
  });

  test('deploy 把 id/version 传给 client，缺配置时失败', () async {
    final handler = ServerManagerDeployHandler(
      runner: (executable, arguments) async => ProcessResult(
        1,
        0,
        jsonEncode(<String, Object?>{'ok': true, 'id': 'billing'}),
        '',
      ),
    );
    final context = PluginInvocationContext(
      pluginId: kServerManagerPluginId,
      dataDirectory: dataDirectory,
    );
    final notConfigured = await handler.invoke(context, <String, Object?>{
      'id': 'billing',
      'version': '1.2.0',
    });
    expect(notConfigured.ok, isFalse);
    expect(notConfigured.code, 'not_configured');

    await writeConfig();
    final result = await handler.invoke(context, <String, Object?>{
      'id': 'billing',
      'version': '1.2.0',
    });
    expect(result.ok, isTrue);
    expect((result.state['last'] as Map)['id'], 'billing');
  });
}
