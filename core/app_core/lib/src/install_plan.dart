import 'app_definition.dart';

/// 依赖解析的产物，供「重建环境」页预览与批量确认。
///
/// 解析器只输出计划，不下载、不安装、不写盘；所有动作都由 UI 明确确认后
/// 再由 P1 的安装器执行。
class InstallPlan {
  const InstallPlan({
    this.ordered = const <AppDefinition>[],
    this.reasons = const <String, String>{},
    this.toInstall = const <AppDefinition>[],
    this.toUpgrade = const <AppDefinition>[],
    this.toKeep = const <AppDefinition>[],
    this.blocked = const <AppDefinition>[],
    this.blockedReasons = const <String, String>{},
    this.missing = const <String>[],
    this.lock = const <String, List<String>>{},
  });

  /// 拓扑顺序：依赖在前，使用方在后。
  final List<AppDefinition> ordered;

  /// `appId@version` → 为什么需要它（「账号清单选择」/「jadx@1.5.7 依赖 …」）。
  final Map<String, String> reasons;

  final List<AppDefinition> toInstall;
  final List<AppDefinition> toUpgrade;
  final List<AppDefinition> toKeep;

  /// 注册表里有定义但装不了（循环、平台不支持、上游被阻断）。
  final List<AppDefinition> blocked;
  final Map<String, String> blockedReasons;

  /// 账号清单或依赖里引用了注册表中不存在的 `appId@version`。
  final List<String> missing;

  /// 依赖闭包快照：`appId` → 精确版本列表（允许同 id 多版本并存）。
  final Map<String, List<String>> lock;

  bool get ok => blocked.isEmpty && missing.isEmpty;

  /// 本次需要下载的总字节数（按目标平台 / 架构只算命中的那个产物）。
  int bytesFor(String platform, String arch) {
    var total = 0;
    for (final definition in toInstall) {
      final artifact = definition.artifactFor(platform, arch);
      if (artifact != null) {
        total += artifact.size;
      }
    }
    return total;
  }
}
