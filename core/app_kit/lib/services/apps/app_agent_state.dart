import 'package:lgroup_app_core/app_core.dart';

/// 应用页「智能体」部分的一条状态。
///
/// 智能体是应用的一个能力入口，不是独立订阅项：订阅、安装设置仍然落在
/// [definition] 上；这里只描述 CLI 入口是否可用。
class AppAgentState {
  const AppAgentState({
    required this.definition,
    required this.binding,
    required this.subscribed,
    required this.installed,
    required this.bundled,
    required this.runnable,
    this.executablePath = '',
    this.error = '',
  });

  final AppDefinition definition;
  final AppAgentBinding binding;
  final bool subscribed;
  final bool installed;

  /// 是否来自桌面端内置目录。
  final bool bundled;

  /// 能否直接执行（Node 脚本 / 未暴露入口为 false）。
  final bool runnable;

  final String executablePath;
  final String error;

  String get id => binding.id;

  String get name {
    final explicit = binding.displayName;
    if (explicit.isNotEmpty) {
      return explicit;
    }
    return '${definition.name} 智能体';
  }

  String get familyId => definition.effectiveFamilyId;

  String get installLabel =>
      binding.install == AppAgentInstall.bundled ? '随桌面端内置' : '独立安装';

  String get loginLabel => switch (binding.login) {
    'inherit' => '登录态继承桌面端',
    'none' => '无需登录',
    _ => '需要 CLI 单独登录（/login）',
  };

  bool get usable => installed && runnable;

  String get statusLabel {
    if (error.isNotEmpty) {
      return '检测失败';
    }
    if (!installed) {
      return '未安装';
    }
    if (!runnable) {
      return '已内置 · 未开放 CLI';
    }
    return subscribed ? '已安装' : '已安装 · 未订阅';
  }
}
