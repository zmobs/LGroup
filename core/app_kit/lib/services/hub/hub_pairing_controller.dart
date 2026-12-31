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
