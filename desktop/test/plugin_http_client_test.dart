import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_http_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('GET 正常返回状态码、响应头与响应体', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..headers.set('x-demo', 'ok')
        ..write('hello');
      request.response.close();
    });

    final response = await fetchPluginHttp(
      Uri.parse('http://127.0.0.1:${server.port}/ok'),
      const <String, String>{'x-test': '1'},
      const Duration(seconds: 2),
    );
    expect(response.statusCode, 200);
    expect(response.headers['x-demo'], 'ok');
    expect(response.body, 'hello');
  });

  test('POST 发送请求体并返回响应', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    String? received;
    server.listen((request) {
      utf8.decoder.bind(request).join().then((body) {
        received = body;
        request.response
          ..statusCode = 201
          ..write('created');
        request.response.close();
      });
    });

    final response = await fetchPluginHttpPost(
      Uri.parse('http://127.0.0.1:${server.port}/create'),
      const <String, String>{'content-type': 'application/json'},
      '{"ok":true}',
      const Duration(seconds: 2),
    );
    expect(response.statusCode, 201);
    expect(response.body, 'created');
    expect(received, '{"ok":true}');
  });

  test('拒绝跟随 3xx 重定向，避免绕过白名单与私网拦截', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    var finalRequested = false;
    server.listen((request) {
      if (request.uri.path == '/redirect') {
        request.response
          ..statusCode = 302
          ..headers.set('location', '/final');
      } else {
        finalRequested = true;
        request.response
          ..statusCode = 200
          ..write('final');
      }
      request.response.close();
    });

    await expectLater(
      fetchPluginHttp(
        Uri.parse('http://127.0.0.1:${server.port}/redirect'),
        const <String, String>{},
        const Duration(seconds: 2),
      ),
      throwsStateError,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(finalRequested, isFalse);
  });
}
