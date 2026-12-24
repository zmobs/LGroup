import 'dart:convert';
import 'dart:io';

import 'package:lgroup_app_kit/services/plugins/plugin_http_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// 这些用例连的是本机回环服务器，DNS 预检要走假实现，避免被私网拦截。
Future<List<InternetAddress>> _publicLookup(String host) async =>
    <InternetAddress>[InternetAddress('93.184.216.34')];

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
      lookup: _publicLookup,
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
      lookup: _publicLookup,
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
        lookup: _publicLookup,
      ),
      throwsStateError,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(finalRequested, isFalse);
  });

  test('白名单域名解析到私网地址时拒绝（DNS rebinding 防护）', () async {
    var sent = false;
    await expectLater(
      fetchPluginHttp(
        Uri.parse('https://api.example.com/ping'),
        const <String, String>{},
        const Duration(seconds: 2),
        lookup: (host) async => <InternetAddress>[InternetAddress('127.0.0.1')],
        client: _FailIfUsedClient(() => sent = true),
      ),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('私网地址'),
        ),
      ),
    );
    expect(sent, isFalse, reason: '被拒的请求不应真正发出');
  });

  test('白名单域名解析到公网地址时放行', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..write('ok');
      request.response.close();
    });

    final response = await fetchPluginHttp(
      Uri.parse('http://127.0.0.1:${server.port}/ok'),
      const <String, String>{},
      const Duration(seconds: 2),
      lookup: (host) async => <InternetAddress>[
        InternetAddress('93.184.216.34'),
      ],
    );
    expect(response.statusCode, 200);
    expect(response.body, 'ok');
  });
}

/// 一旦真的发请求就记为使用；DNS 预检必须在发包之前拦下。
final class _FailIfUsedClient extends http.BaseClient {
  _FailIfUsedClient(this.onUse);

  final void Function() onUse;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    onUse();
    throw StateError('不应发出请求');
  }
}
