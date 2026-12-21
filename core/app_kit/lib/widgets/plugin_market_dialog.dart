import 'dart:async';
import 'dart:io';

import 'package:dobuilder_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';

import '../core/app_feedback.dart';
import '../core/app_confirm.dart';
import '../core/design_tokens.dart';
import '../services/plugins/plugin_catalog_service.dart';
import '../services/plugins/plugin_extension_sync.dart';
import '../services/plugins/plugin_market_service.dart';
import '../services/plugins/plugin_revocations.dart';

Future<void> showPluginMarketDialog(
  BuildContext context, {
  required String dataDirectoryPath,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => PluginMarketPanel(dataDirectoryPath: dataDirectoryPath),
  );
}

/// 插件市场面板：浏览、安装/更新、撤销提示。
///
/// [embedded] 为 true 时不自己包 `AlertDialog`，供管理台放进页面分区。
class PluginMarketPanel extends StatefulWidget {
  const PluginMarketPanel({
    super.key,
    required this.dataDirectoryPath,
    this.embedded = false,
    this.allowInstall = true,
  });

  final String dataDirectoryPath;
  final bool embedded;

  /// 管理台只浏览市场时传 false：不读本机安装态，也不显示安装/更新按钮。
  final bool allowInstall;

  @override
  State<PluginMarketPanel> createState() => _PluginMarketPanelState();
}

class _PluginMarketPanelState extends State<PluginMarketPanel> {
  late final PluginMarketService _service;
  late final PluginExtensionSync _sync;
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;
  List<MarketPluginSummary> _plugins = const <MarketPluginSummary>[];
  final Map<String, String> _installed = <String, String>{};
  final Map<String, PluginRevocation> _revoked = <String, PluginRevocation>{};
  bool _loading = true;
  String? _installingId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service = PluginMarketService(
      dataDirectory: Directory(widget.dataDirectoryPath),
    );
    _sync = PluginExtensionSync(Directory(widget.dataDirectoryPath));
    if (widget.allowInstall) {
      unawaited(_loadInstalled());
    }
    unawaited(_loadRevocations());
    unawaited(_searchPlugins());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _sync.close();
    unawaited(_service.close());
    super.dispose();
  }

  Future<void> _loadInstalled() async {
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: Directory(widget.dataDirectoryPath));
      if (!mounted) {
        return;
      }
      setState(() {
        _installed
          ..clear()
          ..addEntries(
            catalog.installed.values.map(
              (record) => MapEntry(record.id, record.version),
            ),
          );
      });
    } catch (_) {
      // 安装态读取失败不阻塞市场浏览。
    }
  }

  Future<void> _loadRevocations() async {
    final store = PluginRevocationStore(Directory(widget.dataDirectoryPath));
    var changed = false;
    try {
      changed = await store.merge(await _service.revocations());
    } catch (_) {
      // 旧服务端可能没有撤销接口 / 当前断网；用磁盘上的清单兜底。
    }
    final merged = await store.load();
    if (!mounted) {
      return;
    }
    setState(() {
      _revoked
        ..clear()
        ..addAll(merged);
    });
    if (changed) {
      // 撤销记录落盘后让插件目录重新加载，已安装的撤销版本会变成停用。
      await PluginCatalogService.instance.reload();
      await _loadInstalled();
    }
  }

  PluginRevocation? _revocationFor(MarketPluginSummary plugin) {
    final installed = _installed[plugin.id];
    if (installed == null) {
      return null;
    }
    return _revoked[PluginRevocation.keyFor(plugin.id, installed)];
  }

  List<PluginRevocation> get _revokedInstalled => <PluginRevocation>[
    for (final item in _revoked.values)
      if (_installed[item.pluginId] == item.version) item,
  ];

  String _nameFor(String pluginId) {
    return PluginCatalogService.instance.entryFor(pluginId)?.manifest.name ??
        pluginId;
  }

  bool _hasUpdate(MarketPluginSummary plugin) {
    final installed = _installed[plugin.id];
    if (installed == null) {
      return false;
    }
    final remote = PluginVersion.tryParse(plugin.version);
    final local = PluginVersion.tryParse(installed);
    if (remote == null || local == null) {
      return plugin.version != installed;
    }
    return remote > local;
  }

  Widget _buildTrailing(MarketPluginSummary plugin) {
    if (!widget.allowInstall) {
      return Text('v');
    }
    final installed = _installed[plugin.id];
    if (installed == null) {
      return FilledButton(
        onPressed: _installingId == null
            ? () => unawaited(_install(plugin))
            : null,
        child: const Text('安装'),
      );
    }
    final revocation = _revocationFor(plugin);
    if (revocation != null) {
      return Tooltip(
        message: revocation.reason.isEmpty
            ? '该版本已被市场撤销'
            : '该版本已被市场撤销：${revocation.reason}',
        child: OutlinedButton(onPressed: null, child: Text('已撤销 v$installed')),
      );
    }
    if (_hasUpdate(plugin)) {
      return FilledButton(
        onPressed: _installingId == null
            ? () => unawaited(_install(plugin))
            : null,
        child: Text('更新到 v${plugin.version}'),
      );
    }
    return OutlinedButton(onPressed: null, child: Text('已安装 v$installed'));
  }

  Future<void> _searchPlugins() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final plugins = await _service.listPlugins(query: _search.text);
      if (!mounted) {
        return;
      }
      setState(() {
        _plugins = plugins;
        _loading = false;
      });
    } on PluginMarketException catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.message;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '加载插件市场失败：$error';
        });
      }
    }
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_searchPlugins()),
    );
  }

  String _installSummary(MarketResolvedPlugin resolved) {
    final manifest = resolved.manifest;
    final buffer = StringBuffer('版本 ${manifest.version}');
    buffer.write(
      '\n权限：${manifest.permissions.isEmpty ? '无' : manifest.permissions.join('、')}',
    );
    if (manifest.networkHosts.isNotEmpty) {
      buffer.write('\n可访问域名：${manifest.networkHosts.join('、')}');
    }
    buffer.write('\n\n安装后插件只能调用宿主已注册的动作，不会读取保险箱、终端凭据或日记正文。');
    return buffer.toString();
  }

  Future<void> _install(MarketPluginSummary plugin) async {
    if (_installingId != null) {
      return;
    }
    setState(() {
      _error = null;
    });
    final wasInstalled = _installed.containsKey(plugin.id);
    final MarketResolvedPlugin resolved;
    try {
      resolved = await _service.resolve(plugin.id);
    } on PluginMarketException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
      return;
    } catch (error) {
      if (mounted) {
        setState(() => _error = '读取插件信息失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: wasInstalled
          ? '更新「${resolved.manifest.name}」'
          : '安装「${resolved.manifest.name}」',
      message: _installSummary(resolved),
      actionLabel: wasInstalled ? '更新' : '安装',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _installingId = plugin.id;
    });
    try {
      final manifest = await _service.installResolved(resolved);
      await PluginCatalogService.instance.reload();
      if (!mounted) {
        return;
      }
      unawaited(_sync.applyCloudPreference(manifest.id));
      showGlobalAppMessage(
        wasInstalled
            ? '已更新「${manifest.name}」到 ${manifest.version}'
            : '已安装「${manifest.name}」${manifest.version}',
      );
      await _loadInstalled();
    } on PluginMarketException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _installingId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = SizedBox(
      width: widget.embedded ? null : 620,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '官方插件市场。安装后从「插件」页打开；同 id 的已安装版本会覆盖内置版本。'
            '市场版本更高时按钮会变成「更新」。',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            decoration: const InputDecoration(
              hintText: '搜索插件名称或说明',
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              border: OutlineInputBorder(),
              isDense: true,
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
          const SizedBox(height: AppSpacing.md),
          if (_revokedInstalled.isNotEmpty) ...<Widget>[
            Text(
              '已安装但被撤销',
              style: TextStyle(
                fontSize: AppTextSizes.small,
                fontWeight: FontWeight.w600,
                color: scheme.error,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            for (final revocation in _revokedInstalled)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_nameFor(revocation.pluginId)),
                subtitle: Text(
                  'v${revocation.version}'
                  '${revocation.reason.isEmpty ? ' · 该版本已被市场撤销' : ' · ${revocation.reason}'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    color: scheme.error,
                  ),
                ),
                trailing: OutlinedButton(
                  onPressed: null,
                  child: const Text('已停用'),
                ),
              ),
            const Divider(),
          ],
          Text(
            '官方市场',
            style: TextStyle(
              fontSize: AppTextSizes.small,
              fontWeight: FontWeight.w600,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text('正在读取插件市场…'),
            )
          else if (_plugins.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text(
                _error == null ? '没有找到插件。' : '市场暂时不可用，请检查网络或稍后重试。',
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  for (final plugin in _plugins)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(plugin.name),
                      subtitle: Text(
                        'v${plugin.version}'
                        '${plugin.description.isEmpty ? '' : ' · ${plugin.description}'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: AppTextSizes.small),
                      ),
                      trailing: _installingId == plugin.id
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : _buildTrailing(plugin),
                    ),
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
          const Icon(Icons.storefront_outlined, size: 22),
          const SizedBox(width: 8),
          const Text('插件市场'),
        ],
      ),
      content: content,
      actions: <Widget>[
        TextButton(
          onPressed: _loading ? null : () => unawaited(_searchPlugins()),
          child: const Text('刷新'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
