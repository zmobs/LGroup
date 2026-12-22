import 'dart:async';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';

import '../composition/plugin_registry.dart';

import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/core/terminal_platforms.dart';
import 'package:lgroup_app_kit/services/desktop_notification_service.dart';
import 'package:lgroup_app_kit/services/plugins/app_plugin.dart';
import 'package:lgroup_app_kit/services/plugins/audio_sequence_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_action.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_catalog_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_descriptor.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_dispatchers.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_host_policy.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_http_client.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:lgroup_app_kit/widgets/plugin_manager_dialog.dart';
import 'package:lgroup_app_kit/widgets/plugin_market_dialog.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_script_page_host.dart';
import 'package:lgroup_app_kit/widgets/plugin_ui/plugin_ui_tokens.dart';

/// 允许外部（例如顶部快捷入口）请求插件页打开指定插件。
class ToolsPageController {
  _ToolsPageState? _state;

  /// 插件页还没建好时记下的请求，等挂载后补开。
  String? _pendingId;

  void openPlugin(String id) {
    final state = _state;
    if (state == null) {
      _pendingId = id;
      return;
    }
    state.openPluginById(id);
  }

  void _attach(_ToolsPageState state) {
    _state = state;
    final pending = _pendingId;
    if (pending == null) {
      return;
    }
    _pendingId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_state, state) && state.mounted) {
        state.openPluginById(pending);
      }
    });
  }

  void _detach(_ToolsPageState state) {
    if (identical(_state, state)) {
      _state = null;
    }
  }
}

class ToolsPage extends StatefulWidget {
  const ToolsPage({
    super.key,
    required this.dataDirectory,
    this.controller,
    this.eligibility,
  });

  final Directory dataDirectory;
  final ToolsPageController? controller;

  /// 仅供测试 / 组合根注入宿主判定；生产环境取 [PluginHostEligibility.current]。
  /// UI 只用它决定显示，真正的写入拦截在服务层。
  final PluginHostEligibility? eligibility;

  @override
  State<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<ToolsPage> {
  String? _activePluginId;
  String? _activeHostId;
  String? _pendingOpenId;
  PluginActionDispatcher? _activeDispatcher;
  List<PluginHostEntry> _hostEntries = const <PluginHostEntry>[];
  bool _hostLoading = true;

  PluginHostEligibility get hostEligibility =>
      widget.eligibility ?? PluginCatalogService.instance.eligibility;

  @override
  void initState() {
    super.initState();
    widget.controller?._attach(this);
    PluginCatalogService.instance.addListener(_handleCatalogChanged);
    unawaited(_loadHost());
  }

  void _handleCatalogChanged() {
    if (!mounted) {
      return;
    }
    unawaited(_loadHost());
  }

  @override
  void didUpdateWidget(covariant ToolsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.dataDirectory.path != widget.dataDirectory.path) {
      _closePlugin();
      unawaited(_loadHost());
    }
  }

  Future<void> _loadHost() async {
    try {
      final catalog = PluginCatalogService.instance;
      await catalog.load(
        dataDirectory: widget.dataDirectory,
        eligibility: widget.eligibility,
      );
      final entries = catalog.entries;
      if (!mounted) {
        return;
      }
      setState(() {
        _hostEntries = entries;
        _hostLoading = false;
        final activeHostId = _activeHostId;
        if (activeHostId != null) {
          final active = _hostById(activeHostId);
          if (active == null || !active.usable) {
            _disposeActiveDispatcher();
            _activeHostId = null;
          }
        }
      });
      _flushPendingOpen();
    } catch (error, stackTrace) {
      AppLogger.instance.error(
        'Plugins',
        '加载声明式插件目录失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) {
        return;
      }
      setState(() => _hostLoading = false);
      _flushPendingOpen();
    }
  }

  /// 目录还在异步加载时收到的打开请求先记下，加载完再执行；否则随包
  /// 分发插件会被误判为未安装。
  void _flushPendingOpen() {
    final pending = _pendingOpenId;
    if (pending == null) {
      return;
    }
    _pendingOpenId = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        openPluginById(pending);
      }
    });
  }

  PluginHostEntry? _hostById(String id) {
    for (final entry in _hostEntries) {
      // 调用方仍可能拿内置短 id（如 qr_code）来打开；声明式包已经迁到
      // com.dobuilder.<短 id>，这里统一按别名找到同一个条目。
      if (entry.manifest.id == id ||
          entry.builtinId == id ||
          entry.manifest.id == 'com.dobuilder.$id') {
        return entry;
      }
    }
    return null;
  }

  @override
  void dispose() {
    PluginCatalogService.instance.removeListener(_handleCatalogChanged);
    _disposeActiveDispatcher();
    widget.controller?._detach(this);
    super.dispose();
  }

  /// 释放当前插件页持有的 QuickJS 引擎（如果它有脚本）。
  ///
  /// 调度器跟页面同生命周期，不能每次 build 新建：一个插件一次打开只建
  /// 一个运行时，关页、切目录或离开页面时释放。
  void _disposeActiveDispatcher() {
    final dispatcher = _activeDispatcher;
    final pluginId = _activeHostId;
    _activeDispatcher = null;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
    // 页面关闭时音频序列不会随会话一起停，必须显式收尾。
    if (pluginId != null && pluginId.isNotEmpty) {
      unawaited(AudioSequenceService.instance.stopForPlugin(pluginId));
    }
  }

  /// 插件脚本 `plugin.notify` 的宿主出口：先记日志，再走系统通知。
  ///
  /// 通知失败只降级为日志，不影响脚本动作本身的返回值。
  Future<void> _notifyPlugin(String pluginId, String title, String body) async {
    AppLogger.instance.info('Plugin', '插件 $pluginId 通知：$title');
    await DesktopNotificationService.instance.notify(title, body);
  }

  void _closePlugin() {
    _disposeActiveDispatcher();
    setState(() {
      _activePluginId = null;
      _activeHostId = null;
    });
  }

  bool _isAvailable(AppPlugin plugin) =>
      plugin.supports(currentTerminalRole(), currentTerminalPlatform()?.id);

  bool _ensureAvailable(AppPlugin plugin) {
    if (_isAvailable(plugin)) {
      return true;
    }
    context.showAppMessage('「${plugin.title}」不支持当前终端或平台');
    return false;
  }

  void openPluginById(String id) {
    if (!mounted) {
      return;
    }
    if (_hostLoading) {
      _pendingOpenId = id;
      return;
    }
    final host = _hostById(id);
    if (host != null) {
      final builtinId = host.builtinId;
      if (builtinId != null) {
        final plugin = PluginRegistry.byId(builtinId);
        if (plugin != null) {
          _openBuiltin(plugin);
          return;
        }
      }
      _openHost(host);
      return;
    }
    final plugin = PluginRegistry.byId(id);
    if (plugin == null) {
      context.showAppMessage('插件「$id」未安装或不可用，请先到插件市场安装');
      return;
    }
    if (!_ensureAvailable(plugin)) {
      return;
    }
    if (plugin.buildPage != null) {
      _disposeActiveDispatcher();
      setState(() {
        _activeHostId = null;
        _activePluginId = id;
      });
      return;
    }
    unawaited(_openPlugin(plugin));
  }

  /// 打开宿主内置 Dart 页面插件；调用方已经通过目录拿到 [AppPlugin]。
  void _openBuiltin(AppPlugin plugin) {
    if (!_ensureAvailable(plugin)) {
      return;
    }
    if (plugin.buildPage != null) {
      _disposeActiveDispatcher();
      setState(() {
        _activeHostId = null;
        _activePluginId = plugin.id;
      });
      return;
    }
    unawaited(_openPlugin(plugin));
  }

  void _openHost(PluginHostEntry entry) {
    if (!entry.usable) {
      context.showAppMessage(
        entry.disabledReason.isEmpty ? '插件不可用' : entry.disabledReason,
      );
      return;
    }
    _disposeActiveDispatcher();
    final dispatcher = pluginDispatcherForEntry(
      entry: entry,
      dataDirectory: widget.dataDirectory,
      httpFetcher: fetchPluginHttp,
      httpPostFetcher: fetchPluginHttpPost,
      notifier: _notifyPlugin,
    );
    setState(() {
      _activePluginId = null;
      _activeHostId = entry.manifest.id;
      _activeDispatcher = dispatcher;
    });
  }

  Future<void> _openPlugin(AppPlugin plugin) async {
    if (!_ensureAvailable(plugin)) {
      return;
    }
    final buildPage = plugin.buildPage;
    if (buildPage != null) {
      _disposeActiveDispatcher();
      setState(() {
        _activeHostId = null;
        _activePluginId = plugin.id;
      });
      return;
    }
    final configure = plugin.configure;
    if (configure != null) {
      await configure(context);
      return;
    }
    await plugin.activate?.call(context);
  }

  /// 插件页的统一列表：声明式/已安装包与内置 Dart 页面插件共享同一份目录。
  ///
  /// 宿主目录要读资产包（真实异步），首帧还没回来时先用 [PluginCatalog] 的
  /// 内置条目占位，避免插件页闪一下空白；读到目录后立即换成合并结果。
  /// 目录读失败时也保留这份占位，插件页不至于整页空白。
  List<Widget> _catalogCards() {
    if (_hostEntries.isEmpty) {
      return <Widget>[
        for (final descriptor in PluginCatalog.all) ?_builtinCard(descriptor),
      ];
    }
    final cards = <Widget>[];
    for (final entry in _hostEntries) {
      if (entry.isBuiltinUi) {
        final plugin = PluginRegistry.byId(entry.builtinId ?? '');
        if (plugin == null || plugin.hiddenFromToolsPage) {
          continue;
        }
        final available = entry.usable && _isAvailable(plugin);
        cards.add(
          _ToolCard(
            icon: plugin.icon,
            title: plugin.title,
            description: plugin.description,
            actionLabel: available
                ? plugin.actionLabel
                : entry.disabledReason.isNotEmpty
                ? entry.disabledReason
                : '当前终端不可用',
            compatibilityLabels: _hostCompatibilityLabels(entry),
            onTap: available ? () => _openBuiltin(plugin) : null,
          ),
        );
        continue;
      }
      cards.add(
        _ToolCard(
          icon: Icons.extension_outlined,
          title: entry.manifest.name,
          description: entry.manifest.description,
          actionLabel: entry.usable
              ? '打开'
              : entry.disabledReason.isEmpty
              ? '不可用'
              : entry.disabledReason,
          compatibilityLabels: _hostCompatibilityLabels(entry),
          onTap: entry.usable ? () => _openHost(entry) : null,
        ),
      );
    }
    return cards;
  }

  /// 宿主目录加载完成前的内置条目卡片；隐藏项返回 null。
  Widget? _builtinCard(PluginDescriptor descriptor) {
    final plugin = PluginRegistry.byId(descriptor.id);
    if (plugin == null || plugin.hiddenFromToolsPage) {
      return null;
    }
    final available = plugin.canActivate && _isAvailable(plugin);
    return _ToolCard(
      icon: plugin.icon,
      title: plugin.title,
      description: plugin.description,
      actionLabel: available
          ? plugin.actionLabel
          : plugin.canActivate
          ? '当前终端不可用'
          : plugin.actionLabel,
      compatibilityLabels: _compatibilityLabels(plugin),
      onTap: available ? () => _openBuiltin(plugin) : null,
    );
  }

  /// 插件声明的兼容标签：角色按固定顺序，平台按 [kTerminalPlatforms] 顺序。
  List<String> _compatibilityLabels(AppPlugin plugin) {
    final compatibility = plugin.compatibility;
    final labels = <String>[];
    for (final role in TerminalRole.values) {
      if (compatibility.roles.contains(role)) {
        labels.add(role.label);
      }
    }
    for (final platform in kTerminalPlatforms) {
      if (compatibility.platforms.contains(platform.id)) {
        labels.add(platform.label);
      }
    }
    return labels;
  }

  List<String> _hostCompatibilityLabels(PluginHostEntry entry) {
    final compatibility = entry.manifest.compatibility;
    final labels = <String>[];
    for (final role in PluginRole.values) {
      if (compatibility.roles.contains(role)) {
        labels.add(role == PluginRole.primary ? '主终端' : '分身');
      }
    }
    for (final platform in kTerminalPlatforms) {
      if (compatibility.platforms.contains(platform.id)) {
        labels.add(platform.label);
      }
    }
    labels.add(entry.source == PluginEntrySource.installed ? '已安装' : '内置');
    return labels;
  }

  Future<void> _openManager() async {
    await showPluginManagerDialog(context, dataDirectory: widget.dataDirectory);
    if (!mounted) {
      return;
    }
    await _loadHost();
  }

  Future<void> _openMarket() async {
    await showPluginMarketDialog(
      context,
      dataDirectoryPath: widget.dataDirectory.path,
    );
    if (!mounted) {
      return;
    }
    await _loadHost();
  }

  /// 非宿主只展示统一说明，不渲染任何安装 / 管理入口，也不渲染插件卡片。
  Widget _unsupportedView() {
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const PageHeader(title: '插件', subtitle: ''),
          const SizedBox(height: 22),
          Expanded(
            child: EmptyState(
              icon: Icons.extension_outlined,
              title: kPluginHostUnavailableMessage,
              message: '跨端只能读取插件结果，安装、管理与执行请到桌面主终端完成。',
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (!hostEligibility.allowed) {
      return KeyedSubtree(
        key: const ValueKey<String>('plugin-unsupported'),
        child: _unsupportedView(),
      );
    }
    final activeHostId = _activeHostId;
    if (activeHostId != null) {
      final entry = _hostById(activeHostId);
      final dispatcher = _activeDispatcher;
      if (entry != null && entry.usable && dispatcher != null) {
        final env = <String, Object?>{
          'role': currentTerminalRole().name,
          'platform': currentTerminalPlatform()?.id ?? '',
          // 明暗与真实表面色：插件页也要能按当前主题调色，
          // 以前这里只有 role/platform，`{{env.brightness}}` 永远取不到值。
          ...pluginThemeEnv(context),
        };
        if (entry.isScriptUi) {
          final uiEngine = dispatcher is PluginScriptActionDispatcher
              ? dispatcher.uiEngine
              : null;
          if (uiEngine != null) {
            return PluginScriptPageHost(
              key: ValueKey<String>(entry.manifest.id),
              pluginId: entry.manifest.id,
              fallbackTitle: entry.manifest.name,
              engine: uiEngine,
              dispatcher: dispatcher,
              imageResolver: entry.assets.imageProvider,
              env: env,
              onClose: _closePlugin,
            );
          }
        }
        final document = entry.document;
        if (document != null) {
          return PluginPageHost(
            key: ValueKey<String>(entry.manifest.id),
            pluginId: entry.manifest.id,
            document: document,
            dispatcher: dispatcher,
            imageResolver: entry.assets.imageProvider,
            env: env,
            onClose: _closePlugin,
          );
        }
      }
    }

    final activeId = _activePluginId;
    if (activeId != null) {
      final plugin = PluginRegistry.byId(activeId);
      final buildPage = plugin?.buildPage;
      if (plugin != null && buildPage != null) {
        return KeyedSubtree(
          key: ValueKey<String>('native-$activeId'),
          child: buildPage(context, widget.dataDirectory, _closePlugin),
        );
      }
    }

    final cards = _catalogCards();
    return Padding(
      key: const ValueKey<String>('plugin-catalog'),
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: '插件',
            subtitle: '打开已安装插件；也可从插件市场下载安装，或在插件管理中安装本地插件包',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: _openMarket,
                  icon: const Icon(Icons.storefront_outlined, size: 18),
                  label: const Text('插件市场'),
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: _openManager,
                  icon: const Icon(Icons.extension_outlined, size: 18),
                  label: const Text('插件管理'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          Expanded(
            child: _hostLoading
                ? const Padding(
                    padding: EdgeInsets.all(AppSpacing.lg),
                    child: Text('加载中…'),
                  )
                : cards.isEmpty
                ? Center(
                    child: EmptyState(
                      icon: Icons.extension_outlined,
                      title: '还没有安装插件',
                      message: '从插件市场下载安装官方插件，或在插件管理中安装本地插件包。',
                      action: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: _openMarket,
                            icon: const Icon(
                              Icons.storefront_outlined,
                              size: 18,
                            ),
                            label: const Text('打开插件市场'),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          OutlinedButton.icon(
                            onPressed: _openManager,
                            icon: const Icon(
                              Icons.extension_outlined,
                              size: 18,
                            ),
                            label: const Text('安装本地插件'),
                          ),
                        ],
                      ),
                    ),
                  )
                : GridView(
                    padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 380,
                          mainAxisExtent: 212,
                          crossAxisSpacing: AppSpacing.lg,
                          mainAxisSpacing: AppSpacing.lg,
                        ),
                    children: cards,
                  ),
          ),
        ],
      ),
    );
  }
}

class _CompatTag extends StatelessWidget {
  const _CompatTag({
    required this.text,
    required this.color,
    required this.background,
  });

  final String text;
  final Color color;
  final Color background;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadii.pill),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: AppTextSizes.caption,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.actionLabel,
    required this.onTap,
    this.compatibilityLabels = const <String>[],
  });

  final IconData icon;
  final String title;
  final String description;
  final String actionLabel;
  final VoidCallback? onTap;

  /// 插件声明的终端 / 平台限制；为空表示不限制，不占空间。
  final List<String> compatibilityLabels;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final muted = scheme.onSurfaceVariant.withValues(alpha: 0.7);

    return Material(
      color: scheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: enabled
                          ? scheme.primary.withValues(alpha: 0.1)
                          : scheme.surfaceContainerHighest,
                    ),
                    child: Icon(
                      icon,
                      size: 24,
                      color: enabled ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: compatibilityLabels.isEmpty
                        ? const SizedBox.shrink()
                        : Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 4,
                            runSpacing: 4,
                            children: [
                              for (final label in compatibilityLabels)
                                _CompatTag(
                                  text: label,
                                  color: scheme.onSurfaceVariant,
                                  background: scheme.onSurfaceVariant
                                      .withValues(alpha: 0.08),
                                ),
                            ],
                          ),
                  ),
                  if (enabled)
                    Icon(Icons.arrow_outward_rounded, size: 18, color: muted),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTextSizes.heading,
                  fontWeight: FontWeight.w700,
                  color: enabled
                      ? scheme.onSurface
                      : scheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: AppTextSizes.body,
                  height: 1.6,
                  color: muted,
                ),
              ),
              const Spacer(),
              Row(
                children: [
                  Text(
                    actionLabel,
                    style: TextStyle(
                      fontSize: AppTextSizes.body,
                      fontWeight: FontWeight.w600,
                      color: enabled ? scheme.primary : muted,
                    ),
                  ),
                  if (enabled) ...[
                    const SizedBox(width: 5),
                    Icon(
                      Icons.arrow_forward_rounded,
                      size: 14,
                      color: scheme.primary,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
