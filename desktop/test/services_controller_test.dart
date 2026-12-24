import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lgroup_app_kit/services/server_manager/services_config.dart';
import 'package:lgroup_app_kit/services/server_manager/services_controller.dart';

void main() {
  late Directory dataDirectory;
  late List<List<String>> calls;
  late ServicesController controller;

  ProcessResult fakeSsh(String executable, List<String> arguments) {
    calls.add(arguments);
    final joined = arguments.join(' ');
    if (joined.contains("'version'")) {
      return ProcessResult(
        1,
        0,
        jsonEncode(<String, Object?>{'ok': true, 'version': '1.2.3'}),
        '',
      );
    }
    if (joined.contains("'deploy'")) {
      return ProcessResult(
        1,
        0,
        jsonEncode(<String, Object?>{'ok': true, 'message': '部署完成'}),
        '',
      );
    }
    if (joined.contains("'apps'") && joined.contains("'list'")) {
      return ProcessResult(
        1,
        0,
        jsonEncode(<String, Object?>{
          'ok': true,
          'data': <Object?>[
            <String, Object?>{
              'id': 'billing',
              'name': 'Billing',
              'currentVersion': '1.2.0',
              'manifestVersion': '1.2.0',
              'unit': 'billing.service',
            },
          ],
        }),
        '',
      );
    }
    return ProcessResult(1, 0, jsonEncode(<String, Object?>{'ok': true}), '');
  }

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('services_');
    calls = <List<String>>[];
    controller = ServicesController(
      dataDirectory: dataDirectory,
      runner: (executable, arguments) async => fakeSsh(executable, arguments),
    );
  });

  tearDown(() async {
    controller.dispose();
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('默认未启用，没有服务器', () async {
    await controller.load();
    expect(controller.enabled, isFalse);
    expect(controller.servers, isEmpty);
  });

  test('添加服务器后落盘，重新加载仍能读回', () async {
    await controller.load();
    await controller.addServer(
      ServiceServer.create(host: '10.0.0.10', user: 'deploy', name: '测试机'),
    );

    final reloaded = ServicesController(dataDirectory: dataDirectory);
    await reloaded.load();
    addTearDown(reloaded.dispose);

    expect(reloaded.enabled, isTrue);
    expect(reloaded.servers, hasLength(1));
    expect(reloaded.servers.first.host, '10.0.0.10');
    expect(reloaded.servers.first.user, 'deploy');
    expect(reloaded.servers.first.name, '测试机');
    expect(reloaded.servers.first.endpoint, 'deploy@10.0.0.10:22');
  });

  test('testConnection 读取远端版本', () async {
    await controller.load();
    final server = ServiceServer.create(host: '10.0.0.10', user: 'deploy');
    await controller.addServer(server);

    final version = await controller.testConnection(server);
    expect(version, '1.2.3');
    expect(calls.single.join(' '), contains('version'));
  });

  test('listApps 解析 data 行', () async {
    await controller.load();
    final server = ServiceServer.create(host: '10.0.0.10', user: 'deploy');
    await controller.addServer(server);

    final apps = await controller.listApps(server);
    expect(apps, hasLength(1));
    expect(apps.first.id, 'billing');
    expect(apps.first.name, 'Billing');
    expect(apps.first.currentVersion, '1.2.0');
  });

  test('deploy 传 id/version 给远端', () async {
    await controller.load();
    final server = ServiceServer.create(host: '10.0.0.10', user: 'deploy');
    await controller.addServer(server);

    final result = await controller.deploy(server, 'billing', version: '1.2.0');
    expect(result['message'], '部署完成');
    final joined = calls.single.join(' ');
    expect(joined, contains("'deploy'"));
    expect(joined, contains("'billing'"));
    expect(joined, contains('1.2.0'));
  });

  test('移除服务器后回到未启用', () async {
    await controller.load();
    final server = ServiceServer.create(host: '10.0.0.10', user: 'deploy');
    await controller.addServer(server);
    await controller.removeServer(server.id);
    expect(controller.enabled, isFalse);
    expect(controller.servers, isEmpty);
  });
}
