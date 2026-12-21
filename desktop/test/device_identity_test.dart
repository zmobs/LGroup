import 'dart:io';

import 'package:dobuilder_app_kit/services/chat/device_identity.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

void main() {
  late Directory dataDirectory;

  setUp(() async {
    dataDirectory = await Directory.systemTemp.createTemp('dobuilder_device_');
  });

  tearDown(() async {
    await deleteTempDirectory(dataDirectory);
  });

  test('首次生成设备标识并落盘，之后一直复用同一个 id', () async {
    final service = DeviceIdentityService(dataDirectory, hostname: () => '测试机');
    final first = await service.loadOrCreate();
    expect(first.deviceId, startsWith('dev_'));
    expect(first.name, '测试机');
    expect(first.platform, isNotEmpty);

    final file = File(p.join(dataDirectory.path, 'device.json'));
    expect(await file.exists(), isTrue);
    expect((await file.readAsString()).contains(first.deviceId), isTrue);

    // 新实例（模拟重启）读到的仍是同一个 id。
    final second = await DeviceIdentityService(
      dataDirectory,
      hostname: () => '换了名字',
    ).loadOrCreate();
    expect(second.deviceId, first.deviceId);
  });

  test('文件损坏时重新生成而不是让登录卡死', () async {
    final file = File(p.join(dataDirectory.path, 'device.json'));
    await file.writeAsString('{not json');

    final identity = await DeviceIdentityService(
      dataDirectory,
      hostname: () => '测试机',
    ).loadOrCreate();
    expect(identity.deviceId, startsWith('dev_'));
    expect((await file.readAsString()).contains(identity.deviceId), isTrue);
  });

  test('设备 id 是固定形状：dev_ + 32 位 hex，服务端按它复用终端', () async {
    final service = DeviceIdentityService(
      dataDirectory,
      hostname: () => 'a b/c',
    );
    final identity = await service.loadOrCreate();
    expect(RegExp(r'^dev_[0-9a-f]{32}$').hasMatch(identity.deviceId), isTrue);
  });
}
