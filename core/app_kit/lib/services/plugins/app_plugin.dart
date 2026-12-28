import 'dart:io';

import 'package:flutter/material.dart';

import 'package:lgroup_platform_core/platform_core.dart';

import 'plugin_descriptor.dart';

/// 插件在界面上的呈现：图标、页面、动作按钮与配置入口。
///
/// 「这个插件是什么能力」由 [descriptor] 决定（纯 Dart、主终端与分身共用）；
/// 这里只描述「主终端怎么把它画出来」。分身没有窗口，不读这一层。
class AppPlugin {
  const AppPlugin({
    required this.descriptor,
    required this.icon,
    this.actionLabel = '打开工具',
    this.buildPage,
    this.activate,
    this.configure,
    this.hiddenFromToolsPage = false,
  });

  final PluginDescriptor descriptor;
  final IconData icon;
  final String actionLabel;

  /// 在插件页内打开的子页面，[onBack] 用于返回插件列表。
  final Widget Function(
    BuildContext context,
    Directory dataDirectory,
    VoidCallback onBack,
  )?
  buildPage;

  /// 不需要子页面的动作，例如打开对话框或文件选择器。
  final Future<void> Function(BuildContext context)? activate;

  /// 插件自己的配置入口。
  final Future<void> Function(BuildContext context)? configure;

  /// 已提升为内置分区或入口移到设置的功能：不在插件页列表显示。
  final bool hiddenFromToolsPage;

  String get id => descriptor.id;
  String get title => descriptor.title;
  String get description => descriptor.description;
  TerminalCompatibility get compatibility => descriptor.compatibility;
  String? get dashboardContributionId => descriptor.dashboardContributionId;
  List<PluginActionDeclaration> get actions => descriptor.actions;

  bool get canActivate =>
      buildPage != null || activate != null || configure != null;

  bool supports(TerminalRole role, String? platformId) =>
      descriptor.supports(role, platformId);
}
