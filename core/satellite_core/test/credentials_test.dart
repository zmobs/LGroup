import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_satellite_core/dobuilder_satellite_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('satellite_credentials_');
  });

  tearDown(() async {
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  Future<File> writeCredentials({
    required String token,
    String room = 'room_1',
  }) async {
    final file = File(p.join(directory.path, 'chat', 'credentials.json'));
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(<String, Object?>{
        'serverUrl': 'https://chat.test.dev',
        'terminalId': 'term_1',
        'token': token,
        'room': room,
      }),
    );
    return file;
  }

  test('显式参数优先，并补齐默认房间', () async {
    final resolved = await resolveSatelliteCredentials(
      serverUrl: 'chat.test.dev',
      terminalId: 'term_9',
      token: 'tok_9',
      environment: const <String, String>{},
      isWindows: false,
    );
    expect(resolved.source, 'flags');
    expect(resolved.credentials.serverUrl, 'https://chat.test.dev');
    expect(resolved.credentials.terminalId, 'term_9');
    expect(resolved.credentials.room, 'lobby');
  });

  test('环境变量可提供全部凭据', () async {
    final resolved = await resolveSatelliteCredentials(
      environment: const <String, String>{
        kEnvServerUrl: 'https://chat.test.dev',
        kEnvTerminalId: 'term_env',
        kEnvTerminalToken: 'tok_env',
        kEnvTerminalRoom: 'room_env',
      },
      isWindows: false,
    );
    expect(resolved.source, 'environment');
    expect(resolved.credentials.terminalId, 'term_env');
    expect(resolved.credentials.room, 'room_env');
  });

  test('显式参数缺项时报 missing_arguments', () async {
    await expectLater(
      resolveSatelliteCredentials(
        serverUrl: 'https://chat.test.dev',
        environment: const <String, String>{},
        isWindows: false,
      ),
      throwsA(
        isA<SatelliteCredentialException>().having(
          (error) => error.code,
          'code',
          'missing_arguments',
        ),
      ),
    );
  });

  test('从数据目录读取明文凭据', () async {
    await writeCredentials(token: 'plain_token');
    final resolved = await resolveSatelliteCredentials(
      dataDirectory: directory.path,
      environment: const <String, String>{},
      isWindows: false,
    );
    expect(resolved.source, 'file');
    expect(resolved.credentials.token, 'plain_token');
    expect(resolved.credentials.room, 'room_1');
  });

  test('config.json 的 dataDirectory 覆盖默认目录', () async {
    final dataDirectory = Directory(p.join(directory.path, 'custom-data'));
    await Directory(p.join(dataDirectory.path, 'chat')).create(recursive: true);
    await File(p.join(dataDirectory.path, 'chat', 'credentials.json'))
        .writeAsString(
          jsonEncode(<String, Object?>{
            'serverUrl': 'https://chat.test.dev',
            'terminalId': 'term_1',
            'token': 'tok_1',
          }),
        );
    final root = Directory(p.join(directory.path, 'DoBuilder'));
    await root.create(recursive: true);
    await File(p.join(root.path, 'config.json')).writeAsString(
      jsonEncode(<String, Object?>{'dataDirectory': dataDirectory.path}),
    );

    final resolved = await resolveSatelliteCredentials(
      environment: <String, String>{'APPDATA': directory.path},
      isWindows: false,
    );
    expect(resolved.dataDirectory, p.normalize(p.absolute(dataDirectory.path)));
    expect(resolved.credentials.token, 'tok_1');
  });

  test('非 Windows 上 dpapi 凭据给出可操作错误', () async {
    await writeCredentials(token: 'dpapi:v1:AAAA');
    await expectLater(
      resolveSatelliteCredentials(
        dataDirectory: directory.path,
        environment: const <String, String>{},
        isWindows: false,
      ),
      throwsA(
        isA<SatelliteCredentialException>().having(
          (error) => error.message,
          'message',
          contains('DPAPI'),
        ),
      ),
    );
  });

  test('凭据文件不存在时报 missing_credentials', () async {
    await expectLater(
      resolveSatelliteCredentials(
        dataDirectory: directory.path,
        environment: const <String, String>{},
        isWindows: false,
      ),
      throwsA(
        isA<SatelliteCredentialException>().having(
          (error) => error.code,
          'code',
          'missing_credentials',
        ),
      ),
    );
  });
}
