import '../../core/nav_sections.dart';

/// Hub 模式（默认）与旧云端兼容模式的启动 / 业务门禁策略。
///
/// 设计真源：`doc/primary-hub-design.md` §1.2 / §2。
/// - 云端通道状态不参与在线判定与业务门禁；
/// - Hub 模式不启动旧云端 Room 权威路径（RemoteBotAgent 执行代理、账号聊天连接
///   驱动、云端网络监督器、旧 LAN 直连票据协调器）；
/// - 账号 / 应用市场 / 插件清单同步等仍可使用的云端能力只作为可选基础设施，
///   失败不阻塞 Hub，也不参与业务在线 / Task 派发门禁；
/// - 显式 `hub.enabled=false` 时保持旧云端模式全部启动与门禁行为。
class HubStartupPolicy {
  const HubStartupPolicy({required this.hubEnabled});

  final bool hubEnabled;

  /// 桌面 UI 使用本地 Hub 客户端（HubChatController）而不是云端 ChatService。
  bool get useHubClient => hubEnabled;

  /// 启动旧云端 Room 权威路径（RemoteBotAgent + ChatService + LAN 直连协调器）。
  bool get startRemoteBotAgent => !hubEnabled;

  /// 跟随云端账号登录态自动建立 / 切换共享云端聊天连接。
  bool get startAccountChatDriver => !hubEnabled;

  /// 由 RemoteBotAgent 持有的云端网络监督器（cloud_ws + lan_direct 通道）。
  bool get startLegacyCloudNetworkSupervisor => !hubEnabled;

  /// 旧 LAN 直连票据协调器（只加速云端结果回程，已由 HubLink 取代）。
  bool get startLegacyLanDirectCoordinator => !hubEnabled;

  /// 把聊天连接挂到 AccountDataStore，用它的 isConnected 驱动账号在线快照。
  bool get attachCloudChatToAccountStore => !hubEnabled;

  /// 注册 `cloud.connection` / `account.signed_in` 会话级云端指标。
  bool get registerCloudSessionMetrics => !hubEnabled;

  /// 把共享聊天室（云端 Room）WS 注册进统一网络监督器。
  bool get registerSharedRoomChannel => !hubEnabled;

  /// 账号 / 应用市场 / 插件清单同步等云端能力：两种模式都只作为可选基础设施，
  /// 调用方必须用 [runOptionalCloudInfra] 异步启动，失败只记日志、不阻塞 Hub。
  bool get startOptionalCloudInfra => true;

  /// 分区是否需要云端账号登录。
  ///
  /// Hub 模式下智能对话、分身任务、分身（配对 / 链路）由主终端 Hub 承担，
  /// 不因云端账号未登录而阻断；其余账号分区（如来组团）仍沿用旧语义。
  bool sectionRequiresCloudAccount({
    required bool requiresAccount,
    required NavSectionId id,
  }) {
    if (!requiresAccount) {
      return false;
    }
    if (!hubEnabled) {
      return true;
    }
    return !(id == NavSectionId.cloud ||
        id == NavSectionId.satelliteDialog ||
        id == NavSectionId.terminalPlatforms);
  }
}

/// 运行可选云端基础设施任务：吞掉异常交给 [onError]，绝不向上抛、
/// 也不要求调用方 await，从而不阻塞 Hub 启动与业务路径。
Future<void> runOptionalCloudInfra(
  Future<void> Function() task, {
  required void Function(Object error, StackTrace stackTrace) onError,
}) async {
  try {
    await task();
  } on Object catch (error, stackTrace) {
    onError(error, stackTrace);
  }
}
