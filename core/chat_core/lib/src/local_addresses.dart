import 'dart:io';

import 'chat_logger.dart';

/// 本机可对外展示的地址（IPv4 优先），随设备档案上报给云端。
///
/// 只用于「这台设备在哪」的展示，不参与鉴权、配对或派发判定；读不到网卡时
/// 返回空列表，界面显示「IP 未知」，不猜一个看起来像 IP 的字符串。
///
/// 同一台机器常有多块网卡（虚拟网卡、Docker、VPN），这里按系统顺序取前
/// [limit] 个非回环地址；服务端只落第一个，其余留给以后扩展。
///
/// 日志通过 [logger] 注入：core 不直连主工程的 `AppLogger`。
Future<List<String>> localAddressStrings({
  int limit = 3,
  ChatLogger? logger,
}) async {
  if (limit <= 0) {
    return const <String>[];
  }
  final values = <String>[];
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (address.type != InternetAddressType.IPv4) {
          continue;
        }
        final value = address.address.trim();
        if (value.isEmpty || value == '0.0.0.0' || values.contains(value)) {
          continue;
        }
        values.add(value);
        if (values.length >= limit) {
          return values;
        }
      }
    }
  } catch (error, stackTrace) {
    logger?.warn(
      'Network',
      '读取本机地址失败，设备信息里的 IP 将显示为未知',
      error: error,
      stackTrace: stackTrace,
    );
  }
  return values;
}
