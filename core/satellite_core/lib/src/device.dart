/// 主终端侧读取到的终端席位最小投影。
///
/// 只保留版本巡检需要的字段：服务端 `GET /api/terminals/slots` 的 `slots[]`
/// 字段很多，这里不复制整个模型，避免与主界面 `TerminalSlot` 各维护一份。
class SatelliteDevice {
  const SatelliteDevice({
    required this.id,
    required this.label,
    required this.platform,
    required this.isPrimary,
    required this.status,
    required this.online,
    required this.version,
    required this.terminalId,
    required this.hostname,
  });

  /// 席位 id。
  final String id;

  /// 席位名称（用户起的别名）。
  final String label;

  /// 平台 id：macos / linux / windows。
  final String platform;

  final bool isPrimary;

  /// 服务端状态：online / offline / pairing / unclaimed / revoked。
  final String status;

  final bool online;

  /// 设备上报的构建标签（`AgentBuildInfo.label`）。
  final String version;

  /// 已认领席位才有终端 id；未接入为空串。
  final String terminalId;

  final String hostname;

  bool get isRevoked => status == 'revoked';

  bool get isSatellite => !isPrimary;

  /// 已认领且未停用：只有这种席位才可能有版本上报。
  bool get isClaimed => terminalId.isNotEmpty && !isRevoked;

  /// 从 `slots[]` 的单条 JSON 解析；字段缺失时给安全默认值，不丢整台设备。
  static SatelliteDevice? tryParse(Object? value) {
    if (value is! Map) {
      return null;
    }
    final id = value['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final terminalId = value['terminalId'];
    return SatelliteDevice(
      id: id,
      label: value['label'] is String ? value['label'] as String : '',
      platform: value['platform'] is String ? value['platform'] as String : '',
      isPrimary: value['isPrimary'] == true,
      status: value['status'] is String ? value['status'] as String : '',
      online: value['online'] == true,
      version: value['version'] is String ? value['version'] as String : '',
      terminalId: terminalId is String ? terminalId : '',
      hostname: value['hostname'] is String ? value['hostname'] as String : '',
    );
  }

  /// 展示名：优先席位名，其次主机名，最后席位 id。
  String get displayName {
    final alias = label.trim();
    if (alias.isNotEmpty) {
      return alias;
    }
    final host = hostname.trim();
    if (host.isNotEmpty) {
      return host;
    }
    return id;
  }
}
