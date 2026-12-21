import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dobuilder_app_kit/services/static_file_server.dart';

void main() {
  late Directory root;
  late StaticFileServer server;
  late int port;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dobuilder-static-test-');
    await File('${root.path}/index.html').writeAsString('<h1>admin</h1>');
    await Directory('${root.path}/assets').create();
    await File('${root.path}/assets/app.js').writeAsString('console.log(1);');
    await File('${root.path}/data.json').writeAsString('{"ok":true}');

    // 让系统分配一个空闲端口，避免写死端口冲突。
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    port = probe.port;
    await probe.close();

    server = StaticFileServer(root: root.path, port: port);
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    await root.delete(recursive: true);
  });

  test('首页返回 index.html 且 MIME 正确', () async {
    final client = HttpClient();
    final request = await client.get('127.0.0.1', port, '/');
    final response = await request.close();
    final body = await response.transform(systemEncoding.decoder).join();

    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers.contentType?.mimeType, 'text/html');
    expect(body, contains('<h1>admin</h1>'));
    client.close();
  });

  test('资源文件按扩展名返回正确 MIME', () async {
    final client = HttpClient();
    final request = await client.get('127.0.0.1', port, '/assets/app.js');
    final response = await request.close();
    await response.drain();

    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers.contentType?.mimeType, 'text/javascript');
    client.close();
  });

  test('JSON 文件可访问', () async {
    final client = HttpClient();
    final request = await client.get('127.0.0.1', port, '/data.json');
    final response = await request.close();
    final body = await response.transform(systemEncoding.decoder).join();

    expect(response.statusCode, HttpStatus.ok);
    expect(body, '{"ok":true}');
    client.close();
  });

  test('history 路由回退到 index.html', () async {
    final client = HttpClient();
    final request = await client.get('127.0.0.1', port, '/admin/users');
    final response = await request.close();
    final body = await response.transform(systemEncoding.decoder).join();

    expect(response.statusCode, HttpStatus.ok);
    expect(body, contains('<h1>admin</h1>'));
    client.close();
  });

  test('路径穿越被拒绝', () async {
    final client = HttpClient();
    final request = await client.get('127.0.0.1', port, '/../secret.txt');
    final response = await request.close();
    await response.drain();

    expect(
      response.statusCode,
      anyOf(HttpStatus.forbidden, HttpStatus.notFound),
    );
    client.close();
  });

  test('HEAD 请求返回内容长度但无 Body', () async {
    final client = HttpClient();
    final request = await client.head('127.0.0.1', port, '/index.html');
    final response = await request.close();
    final body = await response.transform(systemEncoding.decoder).join();

    expect(response.statusCode, HttpStatus.ok);
    expect(response.headers.contentLength, greaterThan(0));
    expect(body, isEmpty);
    client.close();
  });
}
