/// 主终端侧局域网直连通道的实时快照。
///
/// 只描述「发现 / 连通」状态，不参与在线判定：设备是否在线一律看云端名额状态。
/// 分身的在线绿红仍以云端心跳为唯一真源，这里仅用于网格里的增强通道标识。
class LanDirectSnapshot {
  const LanDirectSnapshot({
    this.discoveredTerminalIds = const <String>{},
    this.connectedTerminalId = '',
  });

  /// 没有挂载或尚未发现任何对端时的空快照。
  static const LanDirectSnapshot none = LanDirectSnapshot();

  /// 当前已收到 beacon 的同网段 daemon（按终端 id）。
  final Set<String> discoveredTerminalIds;

  /// 当前已建立直连的 daemon 终端 id；空串表示未建连。
  final String connectedTerminalId;

  /// 是否已发现该终端同网段在线（可尝试直连）。
  bool isDiscovered(String? terminalId) =>
      terminalId != null &&
      terminalId.isNotEmpty &&
      discoveredTerminalIds.contains(terminalId);

  /// 是否已与该终端建立直连通道。
  bool isConnectedTo(String? terminalId) =>
      terminalId != null &&
      terminalId.isNotEmpty &&
      connectedTerminalId == terminalId;

  bool sameAs(LanDirectSnapshot other) {
    if (connectedTerminalId != other.connectedTerminalId ||
        discoveredTerminalIds.length != other.discoveredTerminalIds.length) {
      return false;
    }
    for (final id in discoveredTerminalIds) {
      if (!other.discoveredTerminalIds.contains(id)) {
        return false;
      }
    }
    return true;
  }
}

/// 收到过的一台同网段 beacon（含未匹配到 bot 名册的），用于现场排查。
class LanBeaconObservation {
  const LanBeaconObservation({
    required this.terminalId,
    required this.name,
    required this.address,
    required this.port,
    required this.matched,
    required this.lastSeenAt,
  });

  final String terminalId;
  final String name;
  final String address;
  final int port;

  /// 是否匹配到当前名册里某个 bot 的 ownerTerminalId。
  final bool matched;
  final DateTime lastSeenAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'terminalId': terminalId,
    'name': name,
    'address': address,
    'port': port,
    'matched': matched,
    'lastSeenAt': lastSeenAt.toIso8601String(),
  };
}

/// 局域网直连协调器的诊断快照：写入 `<数据目录>/lan_direct/status.json`，
/// 供 `dobuilder-version lan` 实时查询（CLI 是现场排查第一入口）。
class LanDirectDiagnostics {
  const LanDirectDiagnostics({
    required this.updatedAt,
    required this.listenerActive,
    required this.listenerError,
    required this.localAddresses,
    required this.packetsReceived,
    required this.lastPacketAt,
    required this.lastPacketFrom,
    required this.lastPacketTerminalId,
    required this.beacons,
    required this.botOwners,
    required this.connectedTerminalId,
    required this.ticketPresent,
    required this.ticketBotId,
    required this.beaconTimeoutSeconds,
  });

  final DateTime updatedAt;
  final bool listenerActive;
  final String listenerError;
  final List<String> localAddresses;
  final int packetsReceived;
  final DateTime? lastPacketAt;
  final String lastPacketFrom;
  final String lastPacketTerminalId;
  final List<LanBeaconObservation> beacons;

  /// 当前名册里所有 bot 的 ownerTerminalId（去重）。
  final List<String> botOwners;
  final String connectedTerminalId;
  final bool ticketPresent;
  final String ticketBotId;
  final int beaconTimeoutSeconds;

  Map<String, Object?> toJson() => <String, Object?>{
    'updatedAt': updatedAt.toIso8601String(),
    'listener': <String, Object?>{
      'active': listenerActive,
      'error': listenerError,
      'localAddresses': localAddresses,
      'packetsReceived': packetsReceived,
      'lastPacketAt': lastPacketAt?.toIso8601String(),
      'lastPacketFrom': lastPacketFrom,
      'lastPacketTerminalId': lastPacketTerminalId,
    },
    'beacons': <Object?>[for (final beacon in beacons) beacon.toJson()],
    'botOwners': botOwners,
    'connectedTerminalId': connectedTerminalId,
    'ticket': <String, Object?>{'present': ticketPresent, 'botId': ticketBotId},
    'beaconTimeoutSeconds': beaconTimeoutSeconds,
  };
}
