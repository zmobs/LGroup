import 'dart:async';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';

import '../core/app_colors.dart';
import '../core/app_confirm.dart';
import '../core/app_feedback.dart';
import '../core/app_logger.dart';
import '../core/design_tokens.dart';
import '../services/plugins/plugin_catalog_service.dart';
import '../services/plugins/plugin_extension_sync.dart';
import '../services/plugins/plugin_host_policy.dart';
import '../services/plugins/plugin_install_service.dart';
import '../services/plugins/plugin_market_service.dart';
import '../services/plugins/plugin_revocations.dart';
import 'empty_state.dart';

Future<void> showPluginMarketDialog(
  BuildContext context, {
  required String dataDirectoryPath,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => PluginMarketPanel(dataDirectoryPath: dataDirectoryPath),
  );
}

enum _MarketFilter { all, installed, updatable }

/// 插件市场面板：浏览、下载安装/更新、撤销提示。
///
/// [embedded] 为 true 时不自己包 `AlertDialog`，供管理台放进页面分区。
class PluginMarketPanel extends StatefulWidget {
  const PluginMarketPanel({
    super.key,
    required this.dataDirectoryPath,
    this.embedded = false,
    this.allowInstall = true,
    this.service,
    this.eligibility,
  });

  final String dataDirectoryPath;
  final bool embedded;

  /// 管理台只浏览市场时传 false：不读本机安装态，也不显示安装/更新按钮。
  final bool allowInstall;

  /// 测试或外部复用时可注入市场客户端；为空时按 [dataDirectoryPath] 自建。
  final PluginMarketService? service;

  /// 仅供测试 / 组合根注入宿主判定；服务层仍会独立拦截写入。
  /// 非宿主时市场目录保持只读，隐藏安装 / 更新入口。
  final PluginHostEligibility? eligibility;

  @override
  State<PluginMarketPanel> createState() => _PluginMarketPanelState();
}

class _PluginMarketPanelState extends State<PluginMarketPanel> {
  PluginHostEligibility get hostEligibility =>
      widget.eligibility ?? PluginHostEligibility.current;

  /// 宿主允许 + 调用方允许，两者都满足才显示安装 / 更新入口。
  bool get _canInstall => widget.allowInstall && hostEligibility.allowed;

  late final PluginMarketService _service;
  late final bool _ownsService;
  late final PluginExtensionSync _sync;
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;
  List<MarketPluginSummary> _plugins = const <MarketPluginSummary>[];
  final Map<String, String> _installed = <String, String>{};

  /// 可回退插件 → 磁盘上保留的比当前低的最高版本；空则无可回退入口。
  final Map<String, String> _rollbackTargets = <String, String>{};
  final Map<String, PluginRevocation> _revoked = <String, PluginRevocation>{};
  bool _installedReady = false;
  bool _loading = true;
  String? _installingId;
  String? _rollingBackId;
  String? _error;
  _MarketFilter _filter = _MarketFilter.all;

  @override
  void initState() {
    super.initState();
    _ownsService = widget.service == null;
    _service =
        widget.service ??
        PluginMarketService(
          dataDirectory: Directory(widget.dataDirectoryPath),
          eligibility: widget.eligibility,
        );
    _sync = PluginExtensionSync(Directory(widget.dataDirectoryPath));
    if (_canInstall) {
      unawaited(_loadInstalled());
    } else {
      _installedReady = true;
    }
    unawaited(_loadRevocations());
    unawaited(_searchPlugins());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _sync.close();
    if (_ownsService) {
      unawaited(_service.close());
    }
    super.dispose();
  }

  Future<void> _loadInstalled() async {
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(dataDirectory: Directory(widget.dataDirectoryPath));
      if (!mounted) {
        return;
      }
      final rollbackTargets = await _scanRollbackTargets(catalog);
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
        _rollbackTargets
          ..clear()
          ..addEntries(rollbackTargets.entries);
        _installedReady = true;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'PluginMarket',
        '读取本机插件安装态失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _installedReady = true);
    }
  }

  /// 逐个读取插件的历史版本目录；单个失败不影响整表刷新。
  /// installedVersions 返回降序；首个严格低于当前版本的就是回退目标。
  Future<Map<String, String>> _scanRollbackTargets(
    PluginCatalogService catalog,
  ) async {
    final result = <String, String>{};
    for (final record in catalog.installed.values) {
      final current = PluginVersion.tryParse(record.version);
      if (current == null) {
        continue;
      }
      try {
        for (final raw in await _service.installer.installedVersions(
          record.id,
        )) {
          final candidate = PluginVersion.tryParse(raw);
          if (candidate != null && candidate < current) {
            result[record.id] = raw;
            break;
          }
        }
      } catch (error) {
        AppLogger.instance.debug(
          'PluginMarket',
          '读取插件 ${record.id} 版本目录失败：$error',
        );
      }
    }
    return result;
  }

  Future<void> _loadRevocations() async {
    final store = PluginRevocationStore(Directory(widget.dataDirectoryPath));
    var changed = false;
    try {
      changed = await store.merge(await _service.revocations());
    } catch (error) {
      // 旧服务端可能没有撤销接口 / 当前断网；用磁盘上的清单兜底。
      AppLogger.instance.debug('PluginMarket', '拉取市场撤销列表失败，改用本机记录：$error');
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

  int get _installedCount =>
      _plugins.where((plugin) => _installed.containsKey(plugin.id)).length;

  int get _updatableCount => _plugins.where(_hasUpdate).length;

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

  List<MarketPluginSummary> _visiblePlugins() {
    switch (_filter) {
      case _MarketFilter.all:
        return _plugins;
      case _MarketFilter.installed:
        return _plugins
            .where((plugin) => _installed.containsKey(plugin.id))
            .toList(growable: false);
      case _MarketFilter.updatable:
        return _plugins.where(_hasUpdate).toList(growable: false);
    }
  }

  Future<void> _searchPlugins() async {
    if (mounted && (!_loading || _error != null)) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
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
      AppLogger.instance.warn('PluginMarket', '读取插件市场目录失败：${error.message}');
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = error.message;
      });
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'PluginMarket',
        '读取插件市场目录异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '加载插件市场失败：$error';
      });
    }
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(
      const Duration(milliseconds: 300),
      () => unawaited(_searchPlugins()),
    );
  }

  void _submitSearch() {
    _debounce?.cancel();
    unawaited(_searchPlugins());
  }

  void _clearSearch() {
    _debounce?.cancel();
    _search.clear();
    setState(() {});
    unawaited(_searchPlugins());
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
    final native = manifest.native;
    if (native != null) {
      final capabilities = native.capabilities.isEmpty
          ? '未声明具体能力'
          : native.capabilities.join('、');
      buffer.write('\n\n原生能力：$capabilities');
      if (native.capabilities.contains('input.keyboard')) {
        buffer.write('\n注意：该插件会读取你在所有程序中输入的按键（包括密码），只在插件页打开时生效。');
      }
      buffer.write('\n原生进程在页面关闭、切换分区或卸载插件时会被停止。');
    }
    buffer.write('\n\n安装后插件只能调用宿主已注册的动作，不会读取保险箱、终端凭据或日记正文。');
    return buffer.toString();
  }

  Future<void> _install(MarketPluginSummary plugin) async {
    if (!_canInstall || _installingId != null || _rollingBackId != null) {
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
      AppLogger.instance.warn(
        'PluginMarket',
        '解析市场插件 ${plugin.id} 失败：${error.message}',
      );
      if (mounted) {
        setState(() => _error = error.message);
      }
      return;
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'PluginMarket',
        '解析市场插件 ${plugin.id} 异常',
        error: error,
        stackTrace: stackTrace,
      );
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
      AppLogger.instance.warn(
        'PluginMarket',
        '安装市场插件 ${plugin.id} 失败：${error.message}',
      );
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'PluginMarket',
        '安装市场插件 ${plugin.id} 异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _installingId = null);
      }
    }
  }

  /// 回退到比当前版本低的最高已保留版本；没有更早版本时入口不显示。
  Future<void> _rollback(MarketPluginSummary plugin) async {
    if (!_canInstall || _installingId != null || _rollingBackId != null) {
      return;
    }
    final currentVersion = _installed[plugin.id];
    if (currentVersion == null) {
      return;
    }
    final confirmed = await showAppConfirm(
      context,
      title: '回退「${plugin.name}」',
      message:
          '将把已安装的 v$currentVersion 切换到更早的保留版本。'
          '\n回退后插件页与数据大盘会立即切回旧版本，无需重启。',
      actionLabel: '回退',
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _rollingBackId = plugin.id;
      _error = null;
    });
    try {
      final version = await _service.installer.rollback(plugin.id);
      await PluginCatalogService.instance.reload();
      if (!mounted) {
        return;
      }
      showGlobalAppMessage('已回退「${plugin.name}」到 v$version');
      await _loadInstalled();
    } on PluginInstallException catch (error) {
      AppLogger.instance.warn(
        'PluginMarket',
        '回退插件 ${plugin.id} 失败：${error.message}',
      );
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'PluginMarket',
        '回退插件 ${plugin.id} 异常',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        setState(() => _error = '回退失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _rollingBackId = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _buildBody(context);
    if (widget.embedded) {
      return body;
    }
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xxl,
        vertical: AppSpacing.xxl,
      ),
      titlePadding: EdgeInsets.zero,
      contentPadding: EdgeInsets.zero,
      actionsPadding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.xs,
        AppSpacing.xl,
        AppSpacing.lg,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.lg),
      ),
      content: SizedBox(width: 760, child: body),
      actions: <Widget>[
        TextButton(
          onPressed: _loading ? null : _submitSearch,
          child: const Text('刷新'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final leading = <Widget>[
      _buildHero(context),
      _buildToolbar(context),
      if (_error != null) _buildErrorBanner(context),
      if (_revokedInstalled.isNotEmpty) _buildRevokedBanner(context),
      const SizedBox(height: AppSpacing.md),
    ];
    if (widget.embedded) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ...leading,
          _buildListArea(context),
          const SizedBox(height: AppSpacing.sm),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ...leading,
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: _buildListArea(context),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }

  Widget _buildHero(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = widget.embedded ? '官方插件市场' : '插件市场';
    final subtitle = !hostEligibility.allowed
        ? hostEligibility.message
        : _canInstall
        ? '从官方市场下载并安装插件，安装后即可在「插件」页打开'
        : '浏览官方市场的插件与版本；安装、启停由各终端的插件页完成';
    return Padding(
      padding: widget.embedded
          ? EdgeInsets.zero
          : const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.lg,
              AppSpacing.xl,
              0,
            ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              scheme.primaryContainer.withValues(alpha: 0.72),
              scheme.surfaceContainerLow,
            ],
          ),
          borderRadius: BorderRadius.circular(AppRadii.lg),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.14)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppRadii.md),
                  ),
                  child: Icon(
                    Icons.storefront_rounded,
                    size: 24,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: AppTextSizes.heading,
                          fontWeight: FontWeight.w700,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xxs),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          height: 1.45,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                IconButton(
                  tooltip: '刷新',
                  onPressed: _loading ? null : _submitSearch,
                  style: IconButton.styleFrom(
                    backgroundColor: scheme.surface.withValues(alpha: 0.72),
                    foregroundColor: scheme.onSurfaceVariant,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  icon: _loading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ),
            if (!_loading || _plugins.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: <Widget>[
                  _statChip(
                    context,
                    icon: Icons.extension_outlined,
                    label: '共 ${_plugins.length} 个插件',
                  ),
                  if (_canInstall)
                    _statChip(
                      context,
                      icon: Icons.check_circle_outline_rounded,
                      label: '已安装 $_installedCount',
                      color: AppColors.success(scheme),
                    ),
                  if (_canInstall && _updatableCount > 0)
                    _statChip(
                      context,
                      icon: Icons.system_update_alt_rounded,
                      label: '可更新 $_updatableCount',
                      color: scheme.primary,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _statChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    Color? color,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = color ?? scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: foreground),
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: TextStyle(
              fontSize: AppTextSizes.caption,
              fontWeight: FontWeight.w600,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final showFilters = _canInstall && (_plugins.isNotEmpty || !_loading);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.xl,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          TextField(
            controller: _search,
            onChanged: _onSearchChanged,
            onSubmitted: (_) => _submitSearch(),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜索插件名称、ID 或说明',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空搜索',
                      onPressed: _clearSearch,
                      icon: const Icon(Icons.close_rounded, size: 18),
                    ),
              isDense: true,
            ),
          ),
          if (showFilters) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: <Widget>[
                _filterChip(
                  context,
                  filter: _MarketFilter.all,
                  label: '全部 ${_plugins.length}',
                ),
                _filterChip(
                  context,
                  filter: _MarketFilter.installed,
                  label: '已安装 $_installedCount',
                ),
                _filterChip(
                  context,
                  filter: _MarketFilter.updatable,
                  label: '可更新 $_updatableCount',
                  enabled: _updatableCount > 0,
                ),
              ],
            ),
          ],
          if (!hostEligibility.allowed)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                hostEligibility.message,
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.error,
                ),
              ),
            )
          else if (!widget.allowInstall)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Text(
                '仅浏览官方市场目录',
                style: TextStyle(
                  fontSize: AppTextSizes.caption,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _filterChip(
    BuildContext context, {
    required _MarketFilter filter,
    required String label,
    bool enabled = true,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _filter == filter;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      showCheckmark: false,
      onSelected: enabled
          ? (_) {
              if (_filter != filter) {
                setState(() => _filter = filter);
              }
            }
          : null,
      labelStyle: TextStyle(
        fontSize: AppTextSizes.small,
        fontWeight: FontWeight.w600,
        color: selected
            ? scheme.onPrimaryContainer
            : enabled
            ? scheme.onSurfaceVariant
            : scheme.onSurfaceVariant.withValues(alpha: 0.45),
      ),
      selectedColor: scheme.primaryContainer,
      backgroundColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
      side: BorderSide(
        color: selected
            ? scheme.primary.withValues(alpha: 0.35)
            : scheme.outlineVariant.withValues(alpha: 0.35),
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildErrorBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        0,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(color: scheme.error.withValues(alpha: 0.22)),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                _error!,
                style: TextStyle(
                  fontSize: AppTextSizes.small,
                  height: 1.45,
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            TextButton(
              onPressed: _loading ? null : _submitSearch,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRevokedBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final revoked = _revokedInstalled;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.md,
        AppSpacing.xl,
        0,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(AppRadii.md),
          border: Border.all(color: scheme.error.withValues(alpha: 0.22)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.gpp_maybe_outlined,
                  size: 18,
                  color: scheme.onErrorContainer,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '已安装的版本已被市场撤销',
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w700,
                    color: scheme.onErrorContainer,
                  ),
                ),
              ],
            ),
            for (final item in revoked)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '${_nameFor(item.pluginId)} v${item.version}'
                        '${item.reason.isEmpty ? '' : ' · ${item.reason}'}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTextSizes.small,
                          height: 1.45,
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xxs,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.error.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                      ),
                      child: Text(
                        '已停用',
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          fontWeight: FontWeight.w700,
                          color: scheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildListArea(BuildContext context) {
    if (_loading) {
      return _buildLoading(context);
    }
    if (_plugins.isEmpty) {
      return _buildEmpty(context);
    }
    final visible = _visiblePlugins();
    if (visible.isEmpty) {
      return _buildFilterEmpty(context);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final gap = AppSpacing.md;
          final twoColumns = constraints.maxWidth >= 620;
          final cardWidth = twoColumns
              ? (constraints.maxWidth - gap) / 2
              : constraints.maxWidth;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: <Widget>[
              for (final plugin in visible)
                SizedBox(
                  width: cardWidth,
                  height: 186,
                  child: _MarketPluginCard(
                    plugin: plugin,
                    allowInstall: _canInstall,
                    installedVersion: _installed[plugin.id],
                    revocation: _revocationFor(plugin),
                    hasUpdate: _hasUpdate(plugin),
                    installedReady: _installedReady,
                    busy: _installingId != null || _rollingBackId != null,
                    installing: _installingId == plugin.id,
                    rollingBack: _rollingBackId == plugin.id,
                    onInstall: () => unawaited(_install(plugin)),
                    rollbackVersion: _canInstall
                        ? _rollbackTargets[plugin.id]
                        : null,
                    onRollback: () => unawaited(_rollback(plugin)),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLoading(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            '正在读取插件市场…',
            style: TextStyle(
              fontSize: AppTextSizes.body,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final hasQuery = _search.text.trim().isNotEmpty;
    final failed = _error != null;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: AppSpacing.xl,
      ),
      child: EmptyState(
        compact: true,
        icon: failed ? Icons.cloud_off_outlined : Icons.storefront_outlined,
        title: failed
            ? '插件市场暂时不可用'
            : hasQuery
            ? '没有找到匹配的插件'
            : '市场里暂时没有插件',
        message: failed
            ? '请检查网络或稍后重试；已经安装的插件仍可正常使用。'
            : hasQuery
            ? '换个关键词试试，或清空搜索查看全部插件。'
            : '官方市场还没有上架插件，稍后再来看看。',
        action: hasQuery
            ? OutlinedButton.icon(
                onPressed: _clearSearch,
                icon: const Icon(Icons.search_off_rounded, size: 18),
                label: const Text('清空搜索'),
              )
            : null,
      ),
    );
  }

  Widget _buildFilterEmpty(BuildContext context) {
    final title = _filter == _MarketFilter.updatable
        ? '暂时没有可更新的插件'
        : '还没有已安装的插件';
    final message = _filter == _MarketFilter.updatable
        ? '已安装的插件都是市场里的最新版本。'
        : '在上方切换「全部」即可浏览并安装市场插件。';
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xl,
        vertical: AppSpacing.xl,
      ),
      child: EmptyState(
        compact: true,
        icon: _filter == _MarketFilter.updatable
            ? Icons.check_circle_outline_rounded
            : Icons.cloud_download_outlined,
        title: title,
        message: message,
        action: OutlinedButton(
          onPressed: () => setState(() => _filter = _MarketFilter.all),
          child: const Text('查看全部插件'),
        ),
      ),
    );
  }
}

class _MarketPluginCard extends StatelessWidget {
  const _MarketPluginCard({
    required this.plugin,
    required this.allowInstall,
    required this.installedVersion,
    required this.revocation,
    required this.hasUpdate,
    required this.installedReady,
    required this.busy,
    required this.installing,
    required this.rollingBack,
    required this.rollbackVersion,
    required this.onInstall,
    required this.onRollback,
  });

  final MarketPluginSummary plugin;
  final bool allowInstall;
  final String? installedVersion;
  final PluginRevocation? revocation;
  final bool hasUpdate;
  final bool installedReady;
  final bool busy;
  final bool installing;
  final bool rollingBack;
  final String? rollbackVersion;
  final VoidCallback onInstall;
  final VoidCallback onRollback;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = _buildStatus(context);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: status.highlight
              ? scheme.primary.withValues(alpha: 0.35)
              : scheme.outlineVariant.withValues(alpha: 0.42),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      scheme.primary.withValues(alpha: 0.18),
                      scheme.primary.withValues(alpha: 0.07),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
                child: Icon(
                  _pluginIcon(plugin.id, plugin.name),
                  size: 22,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            plugin.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.titleLarge,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        _VersionPill(
                          version: plugin.version,
                          highlighted: allowInstall && hasUpdate,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      plugin.id,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            plugin.description.isEmpty ? '暂无插件说明' : plugin.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: AppTextSizes.body,
              height: 1.55,
              color: scheme.onSurfaceVariant,
            ),
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              Icon(status.icon, size: 15, color: status.color),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  status.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AppTextSizes.small,
                    fontWeight: FontWeight.w600,
                    color: status.color,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              status.action ?? const SizedBox.shrink(),
            ],
          ),
        ],
      ),
    );
  }

  _CardStatus _buildStatus(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (!allowInstall) {
      return _CardStatus(
        icon: Icons.verified_outlined,
        color: scheme.primary,
        label: plugin.repo.isEmpty ? '官方市场插件' : plugin.repo,
      );
    }
    if (rollingBack) {
      return _CardStatus(
        icon: Icons.history_rounded,
        color: scheme.primary,
        label: '正在回退…',
        highlight: true,
        action: const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (installing) {
      return _CardStatus(
        icon: Icons.downloading_rounded,
        color: scheme.primary,
        label: '正在下载并安装…',
        highlight: true,
        action: const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (!installedReady) {
      return _CardStatus(
        icon: Icons.sync_rounded,
        color: scheme.onSurfaceVariant,
        label: '读取安装状态…',
      );
    }
    if (installedVersion == null) {
      return _CardStatus(
        icon: Icons.cloud_download_outlined,
        color: scheme.primary,
        label: '尚未安装',
        action: _button(label: '安装', onPressed: busy ? null : onInstall),
      );
    }
    if (revocation != null) {
      final reason = revocation!.reason.isEmpty
          ? '该版本已被市场撤销'
          : '该版本已被市场撤销：${revocation!.reason}';
      return _CardStatus(
        icon: Icons.gpp_bad_outlined,
        color: scheme.error,
        label: '当前版本已撤销',
        action: Tooltip(
          message: reason,
          child: _button(label: '已停用', onPressed: null, outlined: true),
        ),
      );
    }
    if (hasUpdate) {
      return _CardStatus(
        icon: Icons.system_update_alt_rounded,
        color: AppColors.warning(scheme),
        label: '发现新版本',
        highlight: true,
        action: _button(
          label: '更新到 v${plugin.version}',
          onPressed: busy ? null : onInstall,
        ),
      );
    }
    if (rollbackVersion != null) {
      return _CardStatus(
        icon: Icons.check_circle_rounded,
        color: AppColors.success(scheme),
        label: '已安装 v$installedVersion',
        action: _button(
          label: '回退到 v$rollbackVersion',
          onPressed: busy ? null : onRollback,
          outlined: true,
        ),
      );
    }
    return _CardStatus(
      icon: Icons.check_circle_rounded,
      color: AppColors.success(scheme),
      label: '已安装 v$installedVersion',
      action: _button(label: '已安装', onPressed: null, outlined: true),
    );
  }

  Widget _button({
    required String label,
    required VoidCallback? onPressed,
    bool outlined = false,
  }) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll<Size>(Size(0, 34)),
      padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
        EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
      ),
      textStyle: const WidgetStatePropertyAll<TextStyle>(
        TextStyle(fontSize: AppTextSizes.body, fontWeight: FontWeight.w600),
      ),
      shape: WidgetStatePropertyAll<OutlinedBorder>(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadii.sm),
        ),
      ),
    );
    if (outlined) {
      return OutlinedButton(
        onPressed: onPressed,
        style: style,
        child: Text(label),
      );
    }
    return FilledButton(onPressed: onPressed, style: style, child: Text(label));
  }
}

class _CardStatus {
  const _CardStatus({
    required this.icon,
    required this.color,
    required this.label,
    this.action,
    this.highlight = false,
  });

  final IconData icon;
  final Color color;
  final String label;
  final Widget? action;
  final bool highlight;
}

class _VersionPill extends StatelessWidget {
  const _VersionPill({required this.version, required this.highlighted});

  final String version;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        'v$version',
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w700,
          color: highlighted
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

IconData _pluginIcon(String id, String name) {
  final key = '$id $name'.toLowerCase();
  if (key.contains('opencode') ||
      key.contains('deepseek') ||
      key.contains('code')) {
    return Icons.terminal_rounded;
  }
  if (key.contains('motto') || key.contains('座右铭')) {
    return Icons.format_quote_rounded;
  }
  if (key.contains('clean') || key.contains('清理')) {
    return Icons.cleaning_services_rounded;
  }
  if (key.contains('qr') || key.contains('二维码')) {
    return Icons.qr_code_2_rounded;
  }
  if (key.contains('system') || key.contains('系统信息')) {
    return Icons.memory_rounded;
  }
  if (key.contains('public_ip') || key.contains('network')) {
    return Icons.lan_rounded;
  }
  if (key.contains('music') || key.contains('音乐')) {
    return Icons.music_note_rounded;
  }
  if (key.contains('server')) {
    return Icons.dns_rounded;
  }
  if (key.contains('quota') || key.contains('额度')) {
    return Icons.speed_rounded;
  }
  if (key.contains('bookmark') || key.contains('书签')) {
    return Icons.bookmark_rounded;
  }
  if (key.contains('diary') || key.contains('日记')) {
    return Icons.menu_book_rounded;
  }
  if (key.contains('hosts') || key.contains('host')) {
    return Icons.route_rounded;
  }
  if (key.contains('sqlite') || key.contains('database')) {
    return Icons.storage_rounded;
  }
  if (key.contains('startup') || key.contains('启动')) {
    return Icons.rocket_launch_rounded;
  }
  return Icons.extension_rounded;
}
