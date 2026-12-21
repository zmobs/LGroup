import 'protocol.dart';

/// 一次 `role=agent` 连接需要的凭据与房间坐标。
///
/// 只放纯数据：凭据怎么落盘、怎么用 DPAPI / 口令加密，由宿主自己决定
/// （worker 用 `AgentConfig` 适配，主终端用 `ChatCredentialsStore`）。
final class RuntimeConnectionConfig {
  const RuntimeConnectionConfig({
    required this.serverUrl,
    required this.terminalId,
    required this.slotId,
    required this.room,
    required this.displayName,
    required this.claimedAt,
  });

  final String serverUrl;
  final String terminalId;
  final String slotId;
  final String room;
  final String displayName;

  /// 配对时间（毫秒时间戳）。
  final int claimedAt;

  String get wsUrl => agentWsUrl(serverUrl: serverUrl, room: room);

  RuntimeConnectionConfig copyWith({
    String? serverUrl,
    String? terminalId,
    String? slotId,
    String? room,
    String? displayName,
  }) {
    return RuntimeConnectionConfig(
      serverUrl: serverUrl ?? this.serverUrl,
      terminalId: terminalId ?? this.terminalId,
      slotId: slotId ?? this.slotId,
      room: room ?? this.room,
      displayName: displayName ?? this.displayName,
      claimedAt: claimedAt,
    );
  }
}
