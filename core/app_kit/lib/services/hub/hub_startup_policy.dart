import '../../core/nav_sections.dart';

/// 主终端中心化后的启动 / 业务门禁策略：固定 Hub 模式，不再有旧云端 Room 回退分支。
///
/// 设计真源：`doc/primary-hub-design.md` §1.2 / §2。
/// - 云端通道状态不参与在线判定与业务门禁；
/// - 聊天页接本地 Hub daemon，不再启动旧云端 Room 权威路径；
/// - 账号 / 应用市场 / 插件清单同步等仍可使用的云端能力只作为可选基础设施，
///   失败不阻塞 Hub，也不参与业务在线 / Task 派发门禁。
class HubStartupPolicy {
  const HubStartupPolicy();

  /// 桌面 UI 使用本地 Hub 客户端（HubChatController）。
  bool get useHubClient => true;

  /// 账号 / 应用市场 / 插件清单同步等云端能力只作为可选基础设施，
  /// 调用方必须用 [runOptionalCloudInfra] 异步启动，失败只记日志、不阻塞 Hub。
  bool get startOptionalCloudInfra => true;

  /// 分区是否需要云端账号登录。
  ///
  /// 智能对话、分身任务、分身（配对 / 链路）由主终端 Hub 承担，
  /// 不因云端账号未登录而阻断；其余账号分区（如来组团）仍沿用旧语义。
  bool sectionRequiresCloudAccount({
    required bool requiresAccount,
    required NavSectionId id,
  }) {
    if (!requiresAccount) {
      return false;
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
