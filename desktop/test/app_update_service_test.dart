import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:lgroup_app_kit/services/update/app_update_installer.dart';
import 'package:lgroup_app_kit/services/update/app_update_service.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('lgroup_update_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('检查更新解析发布清单并拼出下载地址', () async {
    late Uri seen;
    final client = MockClient((request) async {
      seen = request.url;
      return http.Response(
        jsonEncode(<String, Object?>{
          'appId': 'lgroup',
          'platform': 'windows',
          'arch': 'x64',
          'channel': 'stable',
          'currentVersion': '1.2.0+4',
          'latestVersion': '1.3.0',
          'updateAvailable': true,
          'mandatory': true,
          'serverVersion': '1.0.0',
          'release': <String, Object?>{
            'id': 'rel_1',
            'appId': 'lgroup',
            'platform': 'windows',
            'arch': 'x64',
            'channel': 'stable',
            'version': '1.3.0',
            'build': '',
            'minSupportedVersion': '1.0.0',
            'mandatory': true,
            'rolloutPercent': 100,
            'sha256': 'a' * 64,
            'size': 11,
            'format': 'zip',
            'url': 'https://example.com/lgroup.zip',
            'downloadUrl': '/api/releases/rel_1/download',
            'notes': '稳定性改进',
            'publishedAt': 1700000000000,
          },
        }),
        200,
        headers: <String, String>{'content-type': 'application/json'},
      );
    });
    final service = AppUpdateService(client: client);
    final result = await service.check(
      dataDirectory: tempDir,
      serverUrl: 'https://chat.example.com',
      skipVersion: '1.2.9',
    );
    expect(result.updateAvailable, isTrue);
    expect(result.mandatory, isTrue);
    expect(result.latestVersion, '1.3.0');
    expect(
      result.release?.downloadUrl,
      'https://chat.example.com/api/releases/rel_1/download',
    );
    expect(result.release?.notes, '稳定性改进');
    expect(seen.path, '/api/releases/latest');
    expect(seen.queryParameters['app'], 'lgroup');
    expect(seen.queryParameters['currentVersion'], isNotEmpty);
    expect(seen.queryParameters['deviceId'], isNotEmpty);
    expect(seen.queryParameters['skipVersion'], '1.2.9');
    service.close();
  });

  test('下载更新包校验 SHA-256', () async {
    final payload = utf8.encode('hello update');
    final digest = sha256.convert(payload).toString();
    final release = AppReleaseInfo(
      id: 'rel_1',
      appId: 'lgroup',
      platform: 'windows',
      arch: 'x64',
      channel: 'stable',
      version: '1.3.0',
      build: '',
      sha256: digest,
      size: payload.length,
      format: 'zip',
      downloadUrl: 'https://example.com/lgroup.zip',
      notes: '',
      mandatory: false,
      minSupportedVersion: '',
      publishedAt: 0,
    );
    final update = AppUpdateCheckResult(
      currentVersion: '1.2.0',
      latestVersion: '1.3.0',
      updateAvailable: true,
      mandatory: false,
      release: release,
      serverVersion: '1.0.0',
    );
    final client = MockClient(
      (request) async => http.Response.bytes(payload, 200),
    );
    final service = AppUpdateService(client: client);
    final file = await service.download(update: update, dataDirectory: tempDir);
    expect(await file.readAsBytes(), payload);
    expect(file.path, contains('lgroup-1.3.0-windows-x64.zip'));

    final badUpdate = AppUpdateCheckResult(
      currentVersion: update.currentVersion,
      latestVersion: update.latestVersion,
      updateAvailable: true,
      mandatory: false,
      release: AppReleaseInfo(
        id: release.id,
        appId: release.appId,
        platform: release.platform,
        arch: release.arch,
        channel: release.channel,
        version: release.version,
        build: release.build,
        sha256: 'b' * 64,
        size: release.size,
        format: release.format,
        downloadUrl: release.downloadUrl,
        notes: release.notes,
        mandatory: release.mandatory,
        minSupportedVersion: release.minSupportedVersion,
        publishedAt: release.publishedAt,
      ),
      serverVersion: update.serverVersion,
    );
    await expectLater(
      service.download(update: badUpdate, dataDirectory: tempDir),
      throwsA(isA<AppUpdateException>()),
    );
    service.close();
  });

  test('安装器按平台识别可自动应用的包格式', () {
    const installer = AppUpdateInstaller();
    expect(installer.supportsAutoApply('unknown'), isFalse);
    if (Platform.isWindows) {
      expect(installer.supportsAutoApply('zip'), isTrue);
      expect(installer.supportsAutoApply('exe'), isTrue);
      expect(installer.supportsAutoApply('msi'), isTrue);
      expect(installer.isRestartingFormat('zip'), isTrue);
      expect(installer.isRestartingFormat('exe'), isFalse);
    } else if (Platform.isMacOS) {
      expect(installer.supportsAutoApply('zip'), isTrue);
      expect(installer.supportsAutoApply('dmg'), isTrue);
      expect(installer.isRestartingFormat('zip'), isTrue);
    } else if (Platform.isLinux) {
      expect(installer.supportsAutoApply('tar.gz'), isTrue);
      expect(installer.isRestartingFormat('tgz'), isTrue);
    }
  });
}
