import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lgroup_plugin_core/plugin_core.dart';

import '../services/plugins/plugin_satellite_grants.dart';
import 'plugin_satellite_grant_dialog.dart';

/// 汇总一台分身的目标描述，供安装/更新时让用户按分身确认。
typedef PluginSatelliteTargetsProvider =
    Future<List<PluginSatelliteTarget>> Function();

/// 安装/更新声明了 `satellite` 的插件时，走完「按分身选择 + 明确同意 + 落授权」。
///
/// - 插件不需要分身时直接返回 true；
/// - 返回 false 表示用户取消，或没有任何匹配平台的分身可授权（此时不安装）；
/// - 授权按 `(pluginId, terminalId)` 保存；本次未勾选的旧授权会被撤销。
Future<bool> confirmAndGrantPluginSatellites(
  BuildContext context, {
  required PluginManifest manifest,
  required Directory dataDirectory,
  PluginSatelliteTargetsProvider? targetsProvider,
  PluginSatelliteGrantStore? grantStore,
}) async {
  final spec = manifest.satellite;
  if (spec == null) {
    return true;
  }
  final targets = targetsProvider == null
      ? const <PluginSatelliteTarget>[]
      : await targetsProvider();
  if (!context.mounted) {
    return false;
  }
  final selections = await showPluginSatelliteGrantDialog(
    context,
    manifest: manifest,
    targets: targets,
  );
  if (selections == null) {
    return false;
  }
  final store = grantStore ?? PluginSatelliteGrantStore(dataDirectory);
  final previous = await store.grantsFor(manifest.id);
  final selectedIds = <String>{
    for (final selection in selections) selection.terminalId,
  };
  for (final selection in selections) {
    await store.grant(
      manifest: manifest,
      terminalId: selection.terminalId,
      platform: selection.platform,
    );
  }
  for (final grant in previous) {
    if (!selectedIds.contains(grant.terminalId)) {
      await store.revoke(
        pluginId: manifest.id,
        terminalId: grant.terminalId,
      );
    }
  }
  return true;
}
