import 'dart:io';

/// 随 auth 帧上报的本机标识：主机名 + 非回环 IPv4 地址。
///
/// 只用于主终端「终端平台」页展示设备信息，不参与鉴权、配对或派发判定；
/// 读不到网卡时地址为空列表，服务端界面显示「IP 未知」。
class AgentHostInfo {
  const AgentHostInfo({required this.hostname, required this.ips});

  /// 本机主机名；可能为空串（极简容器里取不到）。
  final String hostname;

  /// 非回环 IPv4 地址，按系统网卡顺序排列，最多 [maxAddresses] 个。
  final List<String> ips;

  static const int maxAddresses = 3;

  /// 现算一次。每次重连都调用，换网络后新地址能跟着 auth 帧带上去。
  static Future<AgentHostInfo> detect() async {
    final addresses = <String>[];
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
          if (value.isEmpty ||
              value == '0.0.0.0' ||
              addresses.contains(value)) {
            continue;
          }
          addresses.add(value);
          if (addresses.length >= maxAddresses) {
            break;
          }
        }
        if (addresses.length >= maxAddresses) {
          break;
        }
      }
    } catch (_) {
      // 读不到网络接口就只报主机名：展示信息缺失不该影响连接。
    }
    return AgentHostInfo(
      hostname: Platform.localHostname.trim(),
      ips: List<String>.unmodifiable(addresses),
    );
  }
}
