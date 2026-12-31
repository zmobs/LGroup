import 'package:flutter/foundation.dart';

/// 桌面 Hub 设备 / 名册管理 UI 依赖的最小控制器接口。
///
/// [HubChatController] 实现本接口；页面只依赖这里声明的方法与状态，
/// 测试可注入轻量假实现而不必启动真实 Hub daemon。
abstract class HubDeviceManagementController implements Listenable {
  bool get isConnected;

  /// 最近一次 `hub.devices.list` 的原始设备条目（含在线 / 传输 / 审批策略）。
  List<Map<String, dynamic>> get hubDevices;
  bool get hubDevicesLoaded;
  bool get hubDevicesLoading;
  String? get hubDevicesError;
  String? get hubDeviceActionError;

  /// 刷新设备名册（`hub.devices.list`）。
  Future<void> refreshHubDevices();

  /// 更新某台设备的审批策略（`hub.device.upsert`），保留其它字段。
  /// 成功返回更新后的设备条目；失败写入 [hubDeviceActionError] 并返回 null。
  Future<Map<String, dynamic>?> updateHubDevicePolicy({
    required String botId,
    required String approvalMode,
    required bool allowWriteAuto,
    required bool allowMediumAuto,
  });

  /// 从名册移除设备（`hub.device.remove`）。
  Future<bool> removeHubDevice(String botId);

  void clearHubDeviceActionError();
}
