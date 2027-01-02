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

  /// 当前在线链路快照（来自 `hub.status` 的 `peers`）。
  List<Map<String, dynamic>> get hubPeers;

  Future<void> connect();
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
