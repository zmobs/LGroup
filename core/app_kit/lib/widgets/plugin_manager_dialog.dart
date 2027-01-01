import 'dart:async';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'app_loading.dart';

import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../services/plugins/plugin_catalog_service.dart';
import '../services/plugins/plugin_extension_sync.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../services/plugins/plugin_market_service.dart';
import '../services/plugins/plugin_ui_action_registry.dart';
import '../services/chat/inventory_service.dart' show CloudPlugin;
import 'plugin_install_consent_dialog.dart';
import 'plugin_satellite_confirmation.dart';
import 'plugin_satellite_grants_dialog.dart';

/// 插件管理：安装本地插件包、启用/停用、卸载。
PluginInstallService _createPluginInstallService(
  Directory dataDirectory,
  PluginHostEligibility? eligibility,
) {
  PluginUiActionRegistry.instance;
  return PluginInstallService(dataDirectory, eligibility: eligibility);
}

Future<void> showPluginManagerDialog(
  BuildContext context, {
  required Directory dataDirectory,
  PluginSatelliteTargetsProvider? satelliteTargetsProvider,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => PluginManagerPanel(
      dataDirectory: dataDirectory,
      satelliteTargetsProvider: satelliteTargetsProvider,
    ),
  );
}

final class _ManagedPlugin {
  const _ManagedPlugin({
    required this.record,
    required this.entry,
    this.olderVersion,
    this.marketVersion,
  });

  final InstalledPluginRecord record;
  final PluginHostEntry? entry;

  /// 比当前版本低的最高版本；为空表示没有可回退的版本。
  final String? olderVersion;

  /// 插件市场里比当前安装版本更高的版本；为空表示没有可更新的版本。
  final String? marketVersion;

  String get name => entry?.manifest.name ?? record.id;
}

/// 插件管理面板：安装本地包、启用/停用、回退、卸载。
///
/// [embedded] 为 true 时不自己包 `AlertDialog`，供管理台放进页面分区。
class PluginManagerPanel extends StatefulWidget {
  const PluginManagerPanel({
    super.key,
    required this.dataDirectory,
    this.embedded = false,
    this.eligibility,
    this.marketService,
    this.satelliteTargetsProvider,
  });

  final Directory dataDirectory;
  final bool embedded;

  /// 可选：提供已配对分身列表，用于声明了 satellite 的插件逐台确认授权。
  final PluginSatelliteTargetsProvider? satelliteTargetsProvider;

  /// 仅供测试 / 组合根注入宿主判定；服务层仍会独立拦截写入。
  final PluginHostEligibility? eligibility;

  /// 仅供测试注入市场客户端；为空时按数据目录新建，用完即关。
  final PluginMarketService? marketService;

  @override
  State<PluginManagerPanel> createState() => _PluginManagerPanelState();
}

class _PluginManagerPanelState extends State<PluginManagerPanel> {
  PluginHostEligibility get hostEligibility =>
      widget.eligibility ?? PluginHostEligibility.current;

  late final PluginInstallService _service = _createPluginInstallService(
    widget.dataDirectory,
    widget.eligibility,
  );
  late final PluginExtensionSync _sync = PluginExtensionSync(
    widget.dataDirectory,
  );
  List<_ManagedPlugin> _plugins = const <_ManagedPlugin>[];
  List<CloudPlugin> _cloudOnlyPlugins = const <CloudPlugin>[];
  List<PluginLoadFailure> _failures = const <PluginLoadFailure>[];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _sync.close();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: widget.dataDirectory);
      final records = catalog.installed;
      final byId = <String, PluginHostEntry>{};
      for (final entry in catalog.entries) {
        if (entry.source == PluginEntrySource.installed) {
          byId[entry.manifest.id] = entry;
        }
      }
      final plugins = <_ManagedPlugin>[
        for (final record in records.values)
          _ManagedPlugin(
            record: record,
            entry: byId[record.id],
            olderVersion: await _olderVersion(record.id, record.version),
          ),
      ]..sort((a, b) => a.name.compareTo(b.name));
      final inventory = await _sync.loadCloudInventory();
      if (!mounted) {
        return;
      }
      setState(() {
        _plugins = plugins;
        _failures = catalog.failures;
        _cloudOnlyPlugins = inventory == null
            ? const <CloudPlugin>[]
            : inventory.plugins
                  .where(
                    (item) => item.enabled && !records.containsKey(item.id),
                  )
                  .toList(growable: false);
        _loading = false;
        _error = null;
      });
      unawaited(_refreshMarketVersions());
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '读取插件失败：$error';
      });
    }
  }

  Future<void> _install() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择插件文件夹（包含 manifest.json）',
    );
    if (path == null || path.trim().isEmpty || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final preview = await _service.inspectDirectory(path);
      if (!mounted) {
        return;
      }
      final previous = _installedManifest(preview.id);
      final confirmed = await showPluginInstallConsentDialog(
        context,
        manifest: preview,
        previousManifest: previous,
        isUpdate: previous != null && previous.version != preview.version,
      );
      if (!confirmed || !mounted) {
        return;
      }
      final satelliteConfirmed = await confirmAndGrantPluginSatellites(
        context,
        manifest: preview,
        dataDirectory: widget.dataDirectory,
        targetsProvider: widget.satelliteTargetsProvider,
      );
      if (!satelliteConfirmed || !mounted) {
        return;
      }
      final manifest = await _installPath(path);
      if (manifest == null || !mounted) {
        return;
      }
      unawaited(_sync.syncOne(manifest.id));
      showGlobalAppMessage('已安装「${manifest.name}」${manifest.version}');
      await _load();
    } on PluginInstallException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  PluginManifest? _installedManifest(String id) {
    for (final plugin in _plugins) {
      if (plugin.record.id == id) {
        return plugin.entry?.manifest;
      }
    }
    return null;
  }

  /// 安装本地包；同版本已存在时询问是否覆盖，方便开发期反复安装。
  Future<PluginManifest?> _installPath(String path) async {
    try {
      return await PluginCatalogService.instance.installFromDirectory(path);
    } on PluginInstallException catch (error) {
      if (!error.message.contains('已安装') || !mounted) {
        rethrow;
      }
      final confirmed = await showAppConfirm(
        context,
        title: '覆盖安装同版本？',
        message: '开发期可以覆盖同版本插件。会替换安装目录与安装记录，旧文件不再保留。',
        actionLabel: '覆盖安装',
        destructive: true,
      );
      if (!confirmed || !mounted) {
        return null;
      }
      return PluginCatalogService.instance.installFromDirectory(
        path,
        replaceExisting: true,
      );
    }
  }

  /// 比当前版本低、且文件仍在的最高版本。
  Future<String?> _olderVersion(String id, String current) async {
    final currentParsed = PluginVersion.tryParse(current);
    if (currentParsed == null) {
      return null;
    }
    final versions = await _service.installedVersions(id);
    for (final raw in versions) {
      final candidate = PluginVersion.tryParse(raw);
      if (candidate != null && candidate < currentParsed) {
        return raw;
      }
    }
    return null;
  }

  /// 后台拉一次市场版本，只给留了更新入口的插件点亮「更新」。
  ///
  /// 市场不可达、服务器未配置或宿主不允许时静默跳过：本地启停、回退、
  /// 卸载都不该被一次网络失败拖住。
  Future<void> _refreshMarketVersions() async {
    if (!hostEligibility.allowed) {
      return;
    }
    final market = _marketService();
    final owned = widget.marketService == null;
    try {
      final summaries = await market.listPlugins(limit: 100);
      _applyMarketVersions(<String, String>{
        for (final summary in summaries) summary.id: summary.version,
      });
    } catch (error) {
      AppLogger.instance.debug('Plugins', '读取市场可更新版本失败：$error');
    } finally {
      if (owned) {
        await market.close();
      }
    }
  }

  PluginMarketService _marketService() {
    return widget.marketService ??
        PluginMarketService(
          dataDirectory: widget.dataDirectory,
          eligibility: widget.eligibility,
        );
  }

  void _applyMarketVersions(Map<String, String> versions) {
    if (!mounted) {
      return;
    }
    setState(() {
      _plugins = <_ManagedPlugin>[
        for (final plugin in _plugins)
          _ManagedPlugin(
            record: plugin.record,
            entry: plugin.entry,
            olderVersion: plugin.olderVersion,
            marketVersion: _newerVersion(
              plugin.record.version,
              versions[plugin.record.id],
            ),
          ),
      ];
    });
  }

  static String? _newerVersion(String installed, String? market) {
    final raw = market?.trim() ?? '';
    if (raw.isEmpty) {
      return null;
    }
    final current = PluginVersion.tryParse(installed);
    final next = PluginVersion.tryParse(raw);
    if (current == null || next == null || next <= current) {
      return null;
    }
    return next.toString();
  }

  Future<void> _update(_ManagedPlugin plugin) async {
    final target = plugin.marketVersion;
    if (target == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final market = _marketService();
    final owned = widget.marketService == null;
    try {
      final resolved = await market.resolve(plugin.record.id);
      if (!mounted) {
        return;
      }
      final confirmed = await showPluginInstallConsentDialog(
        context,
        manifest: resolved.manifest,
        previousManifest: plugin.entry?.manifest,
        isUpdate: true,
      );
      if (!confirmed || !mounted) {
        return;
      }
      final satelliteConfirmed = await confirmAndGrantPluginSatellites(
        context,
        manifest: resolved.manifest,
        dataDirectory: widget.dataDirectory,
        targetsProvider: widget.satelliteTargetsProvider,
      );
      if (!satelliteConfirmed || !mounted) {
        return;
      }
      final manifest = await market.installResolved(resolved);
      await PluginCatalogService.instance.reload();
      unawaited(_sync.syncOne(plugin.record.id));
      showGlobalAppMessage('已更新「${manifest.name}」到 ${manifest.version}');
      await _load();
    } on PluginMarketException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '更新失败：$error');
      }
    } finally {
      if (owned) {
        await market.close();
      }
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _setEnabled(_ManagedPlugin plugin, bool enabled) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await PluginCatalogService.instance.setEnabled(plugin.record.id, enabled);
      unawaited(_sync.syncOne(plugin.record.id));
      await _load();
    } on PluginInstallException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _rollback(_ManagedPlugin plugin) async {
    final target = plugin.olderVersion;
    if (target == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final version = await _service.rollback(plugin.record.id);
      await PluginCatalogService.instance.reload();
      unawaited(_sync.syncOne(plugin.record.id));
      showGlobalAppMessage('已回退「${plugin.name}」到 $version');
      await _load();
    } on PluginInstallException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _uninstall(_ManagedPlugin plugin) async {
    final confirmed = await showAppConfirm(
      context,
      title: '卸载「${plugin.name}」',
      message: '会删除安装目录与安装记录；如果同 id 有内置版本，会回退到内置版本。',
      actionLabel: '卸载',
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await PluginCatalogService.instance.uninstall(plugin.record.id);
      unawaited(_sync.markRemoved(plugin.record.id));
      showGlobalAppMessage('已卸载「${plugin.name}」');
      await _load();
    } on PluginInstallException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final allowed = hostEligibility.allowed;
    final content = SizedBox(
      width: widget.embedded ? null : 540,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!allowed)
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Text(
                hostEligibility.message,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
          if (allowed)
            Text(
              '本地插件包是包含 manifest.json 与 ui.json 的文件夹。'
              '安装后从「插件」页打开；同 id 的已安装版本会覆盖内置版本，'
              '升级后旧版本会保留，可用「回退」切回。',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.onSurfaceVariant,
              ),
            ),
          if (_error != null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              _error!,
              style: TextStyle(
                fontSize: AppTextSizes.small,
                color: scheme.error,
              ),
            ),
          ],
          if (_failures.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(AppRadii.sm),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '以下已安装插件加载失败，已从可用列表中隐藏：',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      fontWeight: FontWeight.w600,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                  for (final failure in _failures)
                    Text(
                      failure.describe,
                      style: TextStyle(
                        fontSize: AppTextSizes.small,
                        color: scheme.onErrorContainer,
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (widget.embedded && allowed)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _install,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('安装本地插件…'),
              ),
            ),
          const SizedBox(height: AppSpacing.md),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text('加载中…'),
            )
          else if (_plugins.isEmpty && _cloudOnlyPlugins.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text(
                '还没有安装任何插件。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  for (final plugin in _plugins)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(plugin.name),
                      subtitle: Text(
                        'v${plugin.record.version}'
                        '${plugin.marketVersion == null ? '' : ' · 可更新 v${plugin.marketVersion}'}'
                        '${plugin.entry == null ? ' · 包无效' : ''}'
                        '${plugin.entry != null && !plugin.entry!.usable ? ' · ${plugin.entry!.disabledReason}' : ''}',
                        style: TextStyle(fontSize: AppTextSizes.small),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (plugin.entry?.manifest.satellite != null)
                            IconButton(
                              tooltip: '分身授权',
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(
                                      showPluginSatelliteGrantsDialog(
                                        context,
                                        manifest: plugin.entry!.manifest,
                                        dataDirectory: widget.dataDirectory,
                                      ),
                                    ),
                              icon: const Icon(
                                Icons.devices_other_outlined,
                                size: 20,
                              ),
                            ),
                          if (plugin.marketVersion != null)
                            IconButton(
                              tooltip: '更新到 v${plugin.marketVersion}',
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_update(plugin)),
                              icon: const Icon(
                                Icons.system_update_alt_rounded,
                                size: 20,
                              ),
                            ),
                          if (plugin.olderVersion != null)
                            IconButton(
                              tooltip: '回退到 v${plugin.olderVersion}',
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_rollback(plugin)),
                              icon: const Icon(Icons.undo_rounded, size: 20),
                            ),
                          Switch(
                            value: plugin.record.enabled,
                            onChanged: _busy || plugin.entry == null
                                ? null
                                : (value) =>
                                      unawaited(_setEnabled(plugin, value)),
                          ),
                          IconButton(
                            tooltip: '卸载',
                            onPressed: _busy
                                ? null
                                : () => unawaited(_uninstall(plugin)),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_cloudOnlyPlugins.isNotEmpty) ...<Widget>[
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.only(
                        top: AppSpacing.xs,
                        bottom: AppSpacing.xxs,
                      ),
                      child: Text(
                        '账号已启用 · 本机未安装',
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    for (final plugin in _cloudOnlyPlugins)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(plugin.id),
                        subtitle: Text(
                          '${plugin.installedVersion.isEmpty ? '' : 'v${plugin.installedVersion} · '}'
                          '在插件市场重新安装后即可使用',
                          style: TextStyle(fontSize: AppTextSizes.small),
                        ),
                        trailing: Icon(
                          Icons.cloud_download_outlined,
                          size: 20,
                          color: scheme.outline,
                        ),
                      ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    if (widget.embedded) {
      return content;
    }
    return AlertDialog(
      title: Row(
        children: <Widget>[
          const Icon(Icons.extension_outlined, size: 22),
          const SizedBox(width: 8),
          const Text('插件管理'),
          const Spacer(),
          if (_busy) const AppLoadingIndicator(strokeWidth: 2),
        ],
      ),
      content: content,
      actions: <Widget>[
        if (allowed)
          TextButton.icon(
            onPressed: _busy ? null : _install,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('安装本地插件…'),
          ),
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
