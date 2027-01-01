import 'package:flutter/foundation.dart';

/// 桌面配对 / 信任管理 UI 依赖的最小 Hub 控制器接口。
///
/// [HubChatController] 实现本接口；页面只依赖这里声明的方法与状态，
/// 测试可注入轻量假实现而不必启动真实 Hub daemon。
abstract class HubPairingController implements Listenable {
  bool get isConnected;
  String get hubId;
  String get hubPublicKey;
  String get hubKeyId;

  /// 最近一次刷新的已配对终端（已合并在线状态与可用传输）。
  List<Map<String, dynamic>> get hubPeers;
  bool get hubPeersLoaded;
  bool get hubPeersLoading;
  String? get hubPeersError;
  String? get hubPeerActionError;

  Future<void> connect();

  /// 拉取 `hub.peers.list` + `hub.link.status` 并合并为带在线状态的列表。
  Future<void> refreshHubPeers({bool includeRevoked = false});

  Future<Map<String, dynamic>?> pairHubPeer({
    required String peerId,
    required String kind,
    required String publicKey,
    String keyId = '',
    String name = '',
    String platform = '',
    Map<String, dynamic>? profile,
  });

  Future<bool> revokeHubPeer(String peerId);
  Future<bool> removeHubPeer(String peerId);
  void clearHubPeerActionError();
}

/// Hub 本地分身（`hub.satellites.*`）的读/写能力。
///
/// 独立于 [HubPairingController]，老的配对假实现无需补齐这些成员；
/// [HubChatController] 同时实现两者，Hub 模式终端页检测到本接口时展示唯一的分身列表。
abstract class HubSatelliteController implements HubPairingController {
  List<Map<String, dynamic>> get hubSatellites;
  bool get hubSatellitesLoaded;
  bool get hubSatellitesLoading;
  String? get hubSatellitesError;
  String? get hubSatelliteActionError;

  Future<void> refreshHubSatellites({bool includeRevoked = false});

  /// 新建一条待安装分身记录，返回 `hub.satellites.create` 结果
  /// （含 `satellite` 与一次性明文 `joinCode` / `joinExpiresAt`）。
  Future<Map<String, dynamic>?> createHubSatellite({
    required String label,
    required String platform,
    String arch = '',
    String approvalMode = 'confirm',
    bool allowWriteAuto = false,
    bool allowMediumAuto = false,
  });

  /// 换一条 join code（旧码立即失效），返回含新 `joinCode` 的结果。
  Future<Map<String, dynamic>?> rotateHubSatelliteJoinCode(String id);

  Future<Map<String, dynamic>?> updateHubSatellite({
    required String id,
    String? label,
    String? platform,
    String? arch,
    String? approvalMode,
    bool? allowWriteAuto,
    bool? allowMediumAuto,
  });

  Future<bool> revokeHubSatellite(String id);
  Future<bool> restoreHubSatellite(String id);
  Future<bool> removeHubSatellite(String id);
  void clearHubSatelliteActionError();
}

/// 一次性配对码会合能力（`hub.pair.code` / `hub.pair.status` / `hub.pair.cancel`）。
///
/// 独立于 [HubPairingController]，老的手动配对假实现无需补齐这些成员；
/// [HubChatController] 同时实现两者，面板检测到本接口时展示配对码入口。
abstract class HubPairingCodeController implements HubPairingController {
  /// 当前配对码会话快照（`code` / `expiresAt` / `expiresAtMs` / `status` / `peer`）。
  Map<String, dynamic>? get hubPairCode;
  String? get hubPairError;
  bool get hubPairBusy;

  Future<Map<String, dynamic>?> generateHubPairCode({String? hubName});
  Future<Map<String, dynamic>?> refreshHubPairStatus();
  Future<bool> cancelHubPairCode();
  void clearHubPairError();
}
