import 'dart:convert';
import 'dart:io';

import 'package:lgroup_plugin_publish_core/lgroup_plugin_publish_core.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory data;
  late HttpServer server;

  setUp(() async {
    data = tempDir('broker_discovery');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path == '/v1/health') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{'ok': true, 'protocol': 1}),
        );
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      if (data.existsSync()) {
        data.deleteSync(recursive: true);
      }
    });
  });

  Future<void> writeEndpoint({
    int protocol = 1,
    int? port,
    String key = 'dbpk_test',
  }) async {
    final dir = Directory(
      '${data.path}${Platform.pathSeparator}plugin_publish',
    );
    await dir.create(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}broker.json').writeAsString(
      jsonEncode(<String, Object?>{
        'protocol': protocol,
        'port': port ?? server.port,
        'pid': pid,
      }),
    );
    await File('${dir.path}${Platform.pathSeparator}keypass.txt')
        .writeAsString(key);
  }

  test('发现可用的管理台代理', () async {
    await writeEndpoint();
    final endpoint = await PublishBrokerEndpoint.discover(data);
    expect(endpoint, isNotNull);
    expect(endpoint!.keypass, 'dbpk_test');
    expect(endpoint.proxyUrl, 'http://127.0.0.1:${server.port}/v1/proxy');
  });

  test('协议不一致 / 缺少口令 / 端点不存在都返回 null', () async {
    expect(await PublishBrokerEndpoint.discover(data), isNull);
    await writeEndpoint(protocol: 99);
    expect(await PublishBrokerEndpoint.discover(data), isNull);
    await writeEndpoint(key: '');
    expect(await PublishBrokerEndpoint.discover(data), isNull);
  });

  test('端口不可达返回 null', () async {
    await writeEndpoint(port: 1);
    expect(await PublishBrokerEndpoint.discover(data), isNull);
  });
}
