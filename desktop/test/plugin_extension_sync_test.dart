import 'dart:convert';
import 'dart:io';

import 'package:dobuilder_app_kit/services/plugins/plugin_extension_sync.dart';
import 'package:dobuilder_app_kit/services/plugins/plugin_install_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

const String _pluginId = 'com.example.demo';

Future<void> _writeCredentials(Directory dataDirectory) async {
  final file = File(p.join(dataDirectory.path, 'chat', 'credentials.json'));
  await file.parent.create(recursive: true);
  await file.writeAsString(
    jsonEncode(<String, Object?>{
      'serverUrl': 'https://chat.example.com',
      'terminalId': 'term_main',
      'token': 'tk_main',
      'room': 'lobby',
    }),
  );
}

Future<void> _writeInstalled(
  Directory dataDirectory, {
  bool enabled = true,
}) async {
  final file = File(p.join(dataDirectory.path, 'plugins', 'installed.json'));
  await file.parent.create(recursive: true);
  await file.writeAsString(
    jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'plugins': <String, Object?>{
        _pluginId: <String, Object?>{
          'version': '1.0.0',
          'enabled': enabled,
          'installedAt': '2026-01-01T00:00:00.000000Z',
          'channel': 'market',
          'source': 'market',
          'sha256': 'a' * 64,
        },
      },
    }),
  );
}

PluginExtensionSync _sync(
  Directory dataDirectory, {
  required Map<String, Object?> cloudPlugin,
}) {
  final client = MockClient((request) async {
    if (request.method == 'GET' && request.url.path == '/api/me/inventory') {
      return http.Response(
        jsonEncode(<String, Object?>{
          'rev': 1,
          'plugins': <Map<String, Object?>>[cloudPlugin],
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    }
    if (request.method == 'PUT' &&
        request.url.path == '/api/me/plugins/$_pluginId') {
      return http.Response('{}', 200);
    }
    return http.Response('not found', 404);
  });
  return PluginExtensionSync(dataDirectory, client: client);
}

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_psync_');
    await _writeCredentials(dataDirectory);
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('卸载留下的停用标记（空版本）不会把重装的插件又关掉', () async {
    await _writeInstalled(dataDirectory);
    final sync = _sync(
      dataDirectory,
      cloudPlugin: <String, Object?>{
        'id': _pluginId,
        'enabled': false,
        'installedVersion': '',
      },
    );

    await sync.applyCloudPreference(_pluginId);

    final records = await PluginInstallService(dataDirectory).listInstalled();
    expect(records[_pluginId]!.enabled, isTrue);
  });

  test('云端带版本的停用仍按用户意愿保持停用', () async {
    await _writeInstalled(dataDirectory);
    final sync = _sync(
      dataDirectory,
      cloudPlugin: <String, Object?>{
        'id': _pluginId,
        'enabled': false,
        'installedVersion': '1.0.0',
      },
    );

    await sync.applyCloudPreference(_pluginId);

    final records = await PluginInstallService(dataDirectory).listInstalled();
    expect(records[_pluginId]!.enabled, isFalse);
  });
}
