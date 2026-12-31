import 'package:flutter/foundation.dart';

import '../models/quick_tool.dart';

/// 一个可注册的快捷入口。
///
/// 内置功能（文件浏览、双屏、音乐、JS 控制台……）通过 provider 声明自己可以出现在
/// 顶部快捷栏；用户是否显示由 [QuickToolsService] 的启用态决定，不再由代码
/// 写死「永远显示、不能删除」。
final class QuickToolProvider {
  const QuickToolProvider({
    required this.tool,
    this.defaultEnabled = true,
    this.isAvailable,
  });

  final QuickTool tool;

  /// 用户从未配置过启用态时的默认是否显示。
  final bool defaultEnabled;

  /// 运行期可用性（例如随包分发的插件是否已安装并启用）。
  final bool Function()? isAvailable;

  bool get available => isAvailable?.call() ?? true;
}

/// 快捷入口 provider 注册表。
///
/// 只负责「有哪些入口可以加」；勾选状态与持久化在 [QuickToolsService]，
/// 界面（管理弹窗）只读这里拿候选列表。
final class QuickToolRegistry {
  QuickToolRegistry._();

  static final QuickToolRegistry instance = QuickToolRegistry._();

  final List<QuickToolProvider> _providers = <QuickToolProvider>[];

  List<QuickToolProvider> get providers =>
      List<QuickToolProvider>.unmodifiable(_providers);

  QuickToolProvider? byId(String id) {
    for (final provider in _providers) {
      if (provider.tool.id == id) {
        return provider;
      }
    }
    return null;
  }

  /// 注册一个入口；同一个 id 重复注册视为编程错误。
  void register(QuickToolProvider provider) {
    final id = provider.tool.id;
    if (id.trim().isEmpty) {
      throw StateError('快捷入口 id 不能为空');
    }
    if (byId(id) != null) {
      throw StateError('快捷入口重复注册：$id');
    }
    _providers.add(provider);
  }

  /// 批量注册；已存在的 id 跳过，便于内置入口在服务构造时幂等补登记。
  void registerAll(Iterable<QuickToolProvider> providers) {
    for (final provider in providers) {
      if (byId(provider.tool.id) == null) {
        register(provider);
      }
    }
  }

  @visibleForTesting
  void resetForTest() {
    _providers.clear();
  }
}
