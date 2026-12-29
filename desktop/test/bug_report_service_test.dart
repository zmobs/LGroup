import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/models/chat_models.dart';
import 'package:lgroup_app_kit/services/bug_report/bug_report_service.dart';

/// 解析 http.MultipartRequest 编码后的请求体，便于断言字段与文件。
class _MultipartPart {
  _MultipartPart({
    required this.name,
    required this.filename,
    required this.contentType,
    required this.bytes,
  });

  final String name;
  final String filename;
  final String contentType;
  final List<int> bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);
}

List<_MultipartPart> _parseMultipart(http.Request request) {
  final contentType = request.headers['content-type'] ?? '';
  final boundaryMatch = RegExp(r'boundary=([^;]+)').firstMatch(contentType);
  expect(boundaryMatch, isNotNull, reason: '缺少 multipart boundary');
  final boundary = boundaryMatch!.group(1)!.trim();
  final raw = latin1.decode(request.bodyBytes);
  final parts = <_MultipartPart>[];
  final segments = raw.split('--$boundary');
  for (var i = 1; i < segments.length; i++) {
    var segment = segments[i];
    if (segment.startsWith('--')) {
      break;
    }
    if (segment.startsWith('\r\n')) {
      segment = segment.substring(2);
    }
    if (segment.endsWith('\r\n')) {
      segment = segment.substring(0, segment.length - 2);
    }
    final headerEnd = segment.indexOf('\r\n\r\n');
    if (headerEnd < 0) {
      continue;
    }
    final headerBlock = segment.substring(0, headerEnd);
    final body = segment.substring(headerEnd + 4);
    String disposition = '';
    String partType = '';
    for (final line in headerBlock.split('\r\n')) {
      final lower = line.toLowerCase();
      if (lower.startsWith('content-disposition:')) {
        disposition = line;
      } else if (lower.startsWith('content-type:')) {
        partType = line.substring(line.indexOf(':') + 1).trim();
      }
    }
    final nameMatch = RegExp(r'name="([^"]*)"').firstMatch(disposition);
    final filenameMatch = RegExp(r'filename="([^"]*)"').firstMatch(disposition);
    parts.add(
      _MultipartPart(
        name: nameMatch?.group(1) ?? '',
        filename: filenameMatch?.group(1) ?? '',
        contentType: partType,
        bytes: latin1.encode(body),
      ),
    );
  }
  return parts;
}

Map<String, String> _fields(List<_MultipartPart> parts) {
  final fields = <String, String>{};
  for (final part in parts) {
    if (part.filename.isEmpty) {
      fields[part.name] = part.text;
    }
  }
  return fields;
}

_MultipartPart? _file(List<_MultipartPart> parts, String name) {
  for (final part in parts) {
    if (part.filename.isNotEmpty && part.name == name) {
      return part;
    }
  }
  return null;
}

http.Response _ok({String id = 'bug_abc123', String status = 'pending'}) {
  return http.Response(
    jsonEncode({'ok': true, 'id': id, 'status': status}),
    200,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp(
      'bug_report_service_',
    );
  });

  tearDown(() async {
    if (await dataDirectory.exists()) {
      await dataDirectory.delete(recursive: true);
    }
  });

  test('submits multipart report with account bearer auth and PNG screenshot', () async {
    final networkFile = File(
      '${dataDirectory.path}${Platform.pathSeparator}network${Platform.pathSeparator}status.json',
    )..parent.createSync(recursive: true);
    networkFile.writeAsStringSync('{"channels":["cloud_ws"]}');
    final lanFile = File(
      '${dataDirectory.path}${Platform.pathSeparator}lan_direct${Platform.pathSeparator}status.json',
    )..parent.createSync(recursive: true);
    lanFile.writeAsStringSync('{"listenerActive":true}');

    await AppLogger.instance.init(dataDirectory);
    AppLogger.instance.info('Test', 'authorization: Bearer super-secret-value');
    AppLogger.instance.info('Test', 'api_key=sk-secret-value');
    AppLogger.instance.info('Test', 'keep-me-normal-log');

    final screenshot = File(
      '${dataDirectory.path}${Platform.pathSeparator}shot.png',
    );
    final screenshotBytes = <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      ...utf8.encode('PNGDATA'),
    ];
    screenshot.writeAsBytesSync(screenshotBytes);

    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return _ok();
    });
    final service = BugReportService(
      dataDirectory: dataDirectory,
      serverUrl: 'https://example.test/',
      client: client,
    );

    final receipt = await service.submit(
      accessToken: 'access-123',
      description: '点击首页按钮没有反应',
      screenshotPath: screenshot.path,
    );

    expect(receipt.id, 'bug_abc123');
    expect(receipt.status, 'pending');
    expect(captured.method, 'POST');
    expect(captured.url.toString(), 'https://example.test/api/bug-reports');
    expect(captured.headers['authorization'], 'Bearer access-123');
    expect(captured.headers.containsKey('x-terminal-id'), isFalse);
    expect(captured.headers.containsKey('x-terminal-token'), isFalse);

    final parts = _parseMultipart(captured);
    final fields = _fields(parts);
    expect(fields['description'], '点击首页按钮没有反应');
    expect(fields['platform'], BugReportService.currentPlatform);
    expect(fields['arch'], BugReportService.currentArch);
    expect(fields['appVersion'], isNotEmpty);
    expect(fields['deviceName'], BugReportService.currentDeviceName);
    expect(fields.containsKey('terminalId'), isFalse);

    final diagnostics =
        jsonDecode(fields['diagnostics']!) as Map<String, dynamic>;
    final app = diagnostics['app'] as Map<String, dynamic>;
    expect(app['name'], 'LGroup');
    expect(app['platform'], BugReportService.currentPlatform);
    expect(diagnostics['networkStatus'], '{"channels":["cloud_ws"]}');
    expect(diagnostics['lanDirect'], '{"listenerActive":true}');
    expect(diagnostics['plugins'], isA<Map<String, dynamic>>());
    final logs = diagnostics['logs'] as String;
    expect(logs, contains('keep-me-normal-log'));
    expect(fields['diagnostics'], isNot(contains('super-secret-value')));
    expect(fields['diagnostics'], isNot(contains('sk-secret-value')));
    expect(logs, isNot(contains('super-secret-value')));

    final shot = _file(parts, 'screenshot');
    expect(shot, isNotNull);
    expect(shot!.filename, 'screenshot.png');
    expect(shot.contentType, 'image/png');
    expect(shot.bytes, screenshotBytes);
  });

  test('uses terminal credentials when not signed in', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return _ok(id: 'bug_terminal');
    });
    final service = BugReportService(
      dataDirectory: dataDirectory,
      serverUrl: 'https://example.test',
      client: client,
    );

    final receipt = await service.submit(
      terminalCredentials: const ChatCredentials(
        serverUrl: 'https://example.test',
        terminalId: 'term_abc',
        token: 'terminal-token-xyz',
      ),
      description: '终端模式报障',
    );

    expect(receipt.id, 'bug_terminal');
    expect(captured.headers['x-terminal-id'], 'term_abc');
    expect(captured.headers['x-terminal-token'], 'terminal-token-xyz');
    expect(captured.headers.containsKey('authorization'), isFalse);
    final fields = _fields(_parseMultipart(captured));
    expect(fields['terminalId'], 'term_abc');
    expect(fields['description'], '终端模式报障');
    expect(_file(_parseMultipart(captured), 'screenshot'), isNull);
  });

  test('sends JPEG screenshot with image/jpeg content type', () async {
    final screenshot = File(
      '${dataDirectory.path}${Platform.pathSeparator}shot.jpeg',
    );
    screenshot.writeAsBytesSync(<int>[
      0xFF,
      0xD8,
      0xFF,
      ...utf8.encode('JPEG'),
    ]);
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return _ok();
    });
    final service = BugReportService(
      dataDirectory: dataDirectory,
      serverUrl: 'https://example.test',
      client: client,
    );

    await service.submit(
      accessToken: 'access-123',
      description: 'jpeg 截图',
      screenshotPath: screenshot.path,
    );

    final shot = _file(_parseMultipart(captured), 'screenshot');
    expect(shot, isNotNull);
    expect(shot!.contentType, 'image/jpeg');
    expect(shot.filename, 'screenshot.jpg');
  });

  test('parses JSON error body into BugReportException', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({'error': '需要账号登录态或有效终端凭据'}),
        401,
        headers: {'content-type': 'application/json'},
      );
    });
    final service = BugReportService(
      dataDirectory: dataDirectory,
      serverUrl: 'https://example.test',
      client: client,
    );

    await expectLater(
      service.submit(accessToken: 'bad-token', description: 'x'),
      throwsA(
        isA<BugReportException>()
            .having((error) => error.message, 'message', '需要账号登录态或有效终端凭据')
            .having((error) => error.statusCode, 'statusCode', 401),
      ),
    );
  });

  test('falls back to HTTP status when error body is not JSON', () async {
    final client = MockClient((request) async {
      return http.Response('gateway timeout', 504);
    });
    final service = BugReportService(
      dataDirectory: dataDirectory,
      serverUrl: 'https://example.test',
      client: client,
    );

    await expectLater(
      service.submit(accessToken: 'token', description: 'x'),
      throwsA(
        isA<BugReportException>()
            .having((error) => error.message, 'message', contains('504'))
            .having((error) => error.statusCode, 'statusCode', 504),
      ),
    );
  });

  test(
    'rejects empty description, missing credentials and unsupported screenshot',
    () async {
      final client = MockClient((request) async => _ok());
      final service = BugReportService(
        dataDirectory: dataDirectory,
        serverUrl: 'https://example.test',
        client: client,
      );

      await expectLater(
        service.submit(accessToken: 'token', description: '   '),
        throwsA(isA<BugReportException>()),
      );
      await expectLater(
        service.submit(description: '没有身份'),
        throwsA(isA<BugReportException>()),
      );

      final webp = File(
        '${dataDirectory.path}${Platform.pathSeparator}shot.webp',
      );
      webp.writeAsBytesSync(<int>[1, 2, 3]);
      await expectLater(
        service.submit(
          accessToken: 'token',
          description: '不支持格式',
          screenshotPath: webp.path,
        ),
        throwsA(
          isA<BugReportException>().having(
            (error) => error.message,
            'message',
            contains('PNG'),
          ),
        ),
      );
    },
  );

  test('redactLogText removes token, api_key and authorization lines', () {
    const raw =
        'INFO started\n'
        'authorization: Bearer abc\n'
        'DEBUG api_key=sk-123\n'
        'WARN refresh token rotated\n'
        'INFO normal line\n';
    final redacted = BugReportService.redactLogText(raw);
    expect(redacted, contains('INFO started'));
    expect(redacted, contains('INFO normal line'));
    expect(redacted, isNot(contains('abc')));
    expect(redacted, isNot(contains('sk-123')));
    expect(redacted, isNot(contains('rotated')));
  });
}
