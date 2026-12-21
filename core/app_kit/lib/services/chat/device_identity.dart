import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../core/app_logger.dart';
import '../../core/atomic_file.dart';

/// 本机持久设备标识。
///
/// 「一台设备一个终端」靠它而不是硬件指纹：换网卡、重装系统、改主机名都会
/// 让指纹漂移，同一台机器就会在账号里长出一串幽灵设备。这里只在第一次
/// 启动时生成一次随机 id 并落盘，之后一直复用。
class DeviceIdentity {
  const DeviceIdentity({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.createdAt,
  });

  /// `dev_<hex>`：只做「同一台设备复用终端」的稳定键，不参与授权。
  final String deviceId;

  /// 设备名（默认主机名），用于「我的设备」列表与终端备注。
  final String name;

  final String platform;
  final DateTime createdAt;

  DeviceIdentity copyWith({String? name}) => DeviceIdentity(
    deviceId: deviceId,
    name: name ?? this.name,
    platform: platform,
    createdAt: createdAt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'deviceId': deviceId,
    'name': name,
    'platform': platform,
    'createdAt': createdAt.millisecondsSinceEpoch,
  };

  static DeviceIdentity? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final deviceId = value['deviceId'];
    if (deviceId is! String || deviceId.trim().isEmpty) {
      return null;
    }
    final name = value['name'];
    final platform = value['platform'];
    final createdAt = value['createdAt'];
    return DeviceIdentity(
      deviceId: deviceId.trim(),
      name: name is String ? name : '',
      platform: platform is String ? platform : '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        createdAt is num ? createdAt.toInt() : 0,
      ),
    );
  }
}

/// 读写 `<数据目录>/device.json`。
///
/// 文件损坏或读不出来时**重新生成**并覆盖：设备 id 丢失最坏结果是账号里多出
/// 一台设备（可在账号页撤销），而卡在「读不出设备标识」会让登录直接失败。
class DeviceIdentityService {
  DeviceIdentityService(this.dataDirectory, {String Function()? hostname})
    : _hostname = hostname ?? (() => Platform.localHostname);

  final Directory dataDirectory;
  final String Function() _hostname;

  static const String _tag = 'DeviceIdentity';

  File get file => File(p.join(dataDirectory.path, 'device.json'));

  /// 读取本机设备标识；没有就生成一份并落盘。
  Future<DeviceIdentity> loadOrCreate() async {
    final existing = await read();
    if (existing != null) {
      return existing;
    }
    final created = DeviceIdentity(
      deviceId: _newDeviceId(),
      name: _safeName(_hostname()),
      platform: Platform.operatingSystem,
      createdAt: DateTime.now(),
    );
    try {
      await writeStringAtomically(file, jsonEncode(created.toJson()));
    } catch (error, stackTrace) {
      // 落盘失败仍返回内存里的标识：本次登录可用，下次启动会重新生成。
      AppLogger.instance.warn(
        _tag,
        '写入设备标识失败，本次运行使用临时标识',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return created;
  }

  /// 只读；文件不存在或解析失败时返回 null。
  Future<DeviceIdentity?> read() async {
    try {
      if (!await file.exists()) {
        return null;
      }
      final decoded = jsonDecode(await file.readAsString());
      final identity = DeviceIdentity.tryParse(decoded);
      if (identity == null) {
        AppLogger.instance.warn(_tag, '设备标识文件格式不正确，将重新生成');
      }
      return identity;
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        _tag,
        '读取设备标识失败，将重新生成',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  static String _newDeviceId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    final hex = bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return 'dev_$hex';
  }

  static String _safeName(String raw) {
    final text = raw.trim().replaceAll(RegExp(r'[*?"<>|]'), '-');
    if (text.isEmpty) {
      return 'DoBuilder 设备';
    }
    return text.length <= 48 ? text : text.substring(0, 48);
  }
}
