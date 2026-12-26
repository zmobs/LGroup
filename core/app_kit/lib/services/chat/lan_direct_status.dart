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
