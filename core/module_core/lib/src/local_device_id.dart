import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// 读取 `<数据目录>/device.json` 里的本机设备标识（`dev_<hex>`）。
///
/// 与主力端 `DeviceIdentityService` 同一份文件格式。CLI / daemon 没有
/// Flutter 层，用它读取或首次生成，保证 `runOn` 绑定与同步 LWW 的
/// `deviceId` 稳定；文件缺失或损坏时返回 null。
Future<String?> readLocalDeviceId(Directory dataDirectory) async {
  try {
    final file = File(p.join(dataDirectory.path, 'device.json'));
    if (!await file.exists()) {
      return null;
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map) {
      return null;
    }
    final id = '${decoded['deviceId'] ?? ''}'.trim();
    return id.isEmpty ? null : id;
  } on Object {
    return null;
  }
}

/// 读取本机设备标识；没有就按主力端同一格式生成并落盘。
///
/// 落盘失败仍返回本次生成的 id：本次运行内 `runOn` 与同步保持一致，
/// 最坏情况是下次启动再生成一次（等价于重装后多一台设备）。
Future<String> ensureLocalDeviceId(
  Directory dataDirectory, {
  String Function()? hostname,
  String? platform,
  DateTime Function()? clock,
}) async {
  final existing = await readLocalDeviceId(dataDirectory);
  if (existing != null) {
    return existing;
  }
  final deviceId = _newDeviceId();
  final document = <String, Object?>{
    'version': 1,
    'deviceId': deviceId,
    'name': _safeName(hostname?.call() ?? Platform.localHostname),
    'platform': platform ?? Platform.operatingSystem,
    'createdAt': (clock?.call() ?? DateTime.now()).millisecondsSinceEpoch,
  };
  try {
    final file = File(p.join(dataDirectory.path, 'device.json'));
    await file.parent.create(recursive: true);
    final temp = File(
      '${file.path}.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    await temp.writeAsString(jsonEncode(document), flush: true);
    try {
      await temp.rename(file.path);
    } on FileSystemException {
      if (await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    }
  } on Object {
    // 写不进去不影响本次运行；调用方按返回值使用。
  }
  return deviceId;
}

String _newDeviceId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return 'dev_$hex';
}

String _safeName(String raw) {
  final text = raw.trim().replaceAll(RegExp(r'[*?"<>|]'), '-');
  if (text.isEmpty) {
    return 'DoBuilder 设备';
  }
  return text.length <= 48 ? text : text.substring(0, 48);
}
