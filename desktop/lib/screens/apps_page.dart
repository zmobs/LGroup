import 'dart:async';
import 'dart:io';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/apps/app_agent_state.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:lgroup_app_kit/services/apps/app_launch_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart';
import 'package:lgroup_app_kit/services/components/host_component_service.dart';
import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
import 'package:lgroup_app_kit/widgets/apps/app_icon_tile.dart';
import 'package:lgroup_app_kit/widgets/empty_state.dart';
import 'package:lgroup_app_kit/widgets/page_header.dart';
import 'package:flutter/material.dart';

import 'apps/app_detail_dialog.dart';
import 'apps/app_grid_tile.dart';
import 'apps/app_rebuild_sheet.dart';

/// 「应用」页：公共库全部应用的桌面式图标网格。
///
/// - 图标彩色表示「已订阅且已安装」，灰显表示未订阅 / 未安装 / 本机不兼容；
/// - 点击图标打开详情弹窗，订阅、安装、启动与高级设置都在弹窗里完成；
/// - 安装检测与运行选项只在本机生效，机器人能力面仍只认已订阅应用。
class AppsPage extends StatefulWidget {
  const AppsPage({
    super.key,
    required this.service,
    this.account,
    this.appCatalog,
    this.launchService,
  });

  /// 由组合根注入的共享服务，避免页面与机器人各持一份配置视图。
  final AppManagerService service;

  /// 全局账号状态；登录 / 换账号后重拉账号启用清单。
  final AccountController? account;

  /// 应用目录：离线快照 + 服务端定义 + 账号订阅。
  final AppCatalogStore? appCatalog;

  /// 启动分派；测试可注入替身，生产按目录自动构造。
  final AppLaunchService? launchService;

  @override
  State<AppsPage> createState() => _AppsPageState();
}

class _AppsPageState extends State<AppsPage> {
  static const String _logTag = 'Apps';

  /// 已迁出应用页的条目：`server_manager` 现在是普通插件（服务），
  /// 不再作为可安装/启动的应用出现（能力本身仍保留给 app.invoke）。
  static const Set<String> _hiddenAppIds = <String>{'server_manager'};

  /// 安装检测一次并行探测的应用数；太多会同时拉起过多子进程。
  static const int _detectConcurrency = 6;

  late final AppManagerService _service = widget.service;
  late final InventoryService _inventory = InventoryService(
    dataDirectory: _service.dataDirectory,
  );

  /// 账号层启用清单：缺省 = 启用，只有显式停用的应用在集合里。
  Set<String> _cloudDisabledAppIds = const <String>{};
  bool _cloudInventoryLoaded = false;

  List<AppEntryState> _entries = const <AppEntryState>[];
  List<AppAgentState> _agents = const <AppAgentState>[];

  /// 可选系统组件（`surfaces: [component]`）：不进应用网格，单独一段展示。
  List<HostComponentStatus> _components = const <HostComponentStatus>[];

  /// 组件安装进度：id → 当前阶段与百分比（-1 表示总大小未知）。
  final Map<String, _ComponentProgress> _componentProgress =
      <String, _ComponentProgress>{};
  AppLaunchService? _launchService;

  /// 只有首次加载（网格还是空的时候）才显示骨架屏；后续刷新保留现有网格，
  /// 避免订阅 / 安装后整页闪一下骨架。
  bool _loading = true;
  bool _refreshing = false;
  bool _busy = false;
  String? _error;

  /// 详情弹窗打开期间不刷新网格：订阅 / 安装的中间态等关窗后统一刷新一次。
  bool _detailOpen = false;

  /// 刷新代际：并发刷新只让最后一次结果落地。
  int _reloadGeneration = 0;

  /// 多个事件源（目录通知、弹窗回调、关窗）短时间连续触发时合并成一次刷新。
  Timer? _reloadDebounce;

  /// 管理台改完本机配置（安装包 / 运行选项）后刷新网格与状态。
  LocalManageWatch? _configWatch;

  /// 下一次合并刷新是否绕过缓存 TTL（用户手动刷新 / 弹窗写操作之后）。
  bool _pendingForceReload = false;

  @override
  void initState() {
    super.initState();
    _launchService = _resolveLaunchService();
    widget.account?.addListener(_handleAccountChanged);
    widget.appCatalog?.addListener(_handleCatalogChanged);
    _configWatch = LocalManageWatch(
      dataDirectory: _service.dataDirectory,
      onAppsConfigChanged: () {
        if (mounted) {
          _scheduleReload();
        }
      },
    )..start();
    unawaited(_reload());
  }

  @override
  void didUpdateWidget(AppsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.account, oldWidget.account)) {
      oldWidget.account?.removeListener(_handleAccountChanged);
      widget.account?.addListener(_handleAccountChanged);
      unawaited(_reload());
    }
    if (!identical(widget.appCatalog, oldWidget.appCatalog)) {
      oldWidget.appCatalog?.removeListener(_handleCatalogChanged);
      widget.appCatalog?.addListener(_handleCatalogChanged);
      _launchService = _resolveLaunchService();
      unawaited(_reload());
    }
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    _configWatch?.stop();
    widget.account?.removeListener(_handleAccountChanged);
    widget.appCatalog?.removeListener(_handleCatalogChanged);
    _inventory.close();
    super.dispose();
  }

  AppLaunchService? _resolveLaunchService() {
    if (widget.launchService != null) {
      return widget.launchService;
    }
    final store = widget.appCatalog;
    return store == null ? null : AppLaunchService(store: store);
  }

  void _handleAccountChanged() {
    if (mounted) {
      _scheduleReload();
    }
  }

  void _handleCatalogChanged() {
    if (mounted) {
      _scheduleReload();
    }
  }

  /// 合并短时间内的多次刷新请求：订阅时页面会同时收到目录通知、弹窗回调和
  /// 关窗回调，串起来只刷新一次，界面不再连续 loading。
  void _scheduleReload({bool force = false}) {
    if (_detailOpen) {
      return;
    }
    if (force) {
      _pendingForceReload = true;
    }
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(const Duration(milliseconds: 180), () {
      _reloadDebounce = null;
      if (mounted) {
        final forceReload = _pendingForceReload;
        _pendingForceReload = false;
        unawaited(_reload(force: forceReload));
      }
    });
  }

  /// 账号已登录时走账号级本地缓存（先缓存后刷新）；未登录退回终端凭据直读。
  Future<CloudInventory?> _loadInventory({required bool force}) {
    final account = widget.account;
    if (account != null && account.signedIn) {
      return account.data.loadInventory(refresh: true, force: force);
    }
    return _inventory.load(refresh: true);
  }

  Future<void> _reload({bool force = false}) async {
    final store = widget.appCatalog;
    final generation = ++_reloadGeneration;
    final showSkeleton = _entries.isEmpty;
    setState(() {
      if (showSkeleton) {
        _loading = true;
      } else {
        _refreshing = true;
      }
    });
    try {
      final inventory = await _loadInventory(force: force);
      final definitions = (store?.libraryLatest ?? const <AppDefinition>[])
          .where((definition) => !_hiddenAppIds.contains(definition.id))
          .toList(growable: false);
      // 组件与普通应用共用一份签名目录，但只有应用进网格。
      final appDefinitions = <AppDefinition>[
        for (final definition in definitions)
          if (!definition.isComponent) definition,
      ];
      final entries = await _resolveEntries(appDefinitions, store);
      final agents = await _resolveAgents(appDefinitions, entries, store);
      final components = _resolveComponents(definitions, store);
      entries.sort(_compareEntries);
      if (!mounted || generation != _reloadGeneration) {
        return;
      }
      setState(() {
        _entries = List<AppEntryState>.unmodifiable(entries);
        _agents = List<AppAgentState>.unmodifiable(agents);
        _components = List<HostComponentStatus>.unmodifiable(components);
        _cloudDisabledAppIds = inventory?.disabledAppIds ?? const <String>{};
        _cloudInventoryLoaded = inventory != null;
        _error = null;
        _loading = false;
        _refreshing = false;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '刷新应用网格失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted && generation == _reloadGeneration) {
        setState(() {
          _loading = false;
          _refreshing = false;
          _error = '$error';
        });
      }
    }
  }

  /// 解析每条应用定义绑定的智能体入口。
  ///
  /// 内置入口优先读桌面端目录（版本号通配）；找不到时，按绑定声明的
  /// `fallbackExternal` 再走常规检测（PATH / 独立安装）。
  Future<List<AppAgentState>> _resolveAgents(
    List<AppDefinition> definitions,
    List<AppEntryState> entries,
    AppCatalogStore? store,
  ) async {
    final agents = <AppAgentState>[];
    for (final definition in definitions) {
      // 普通应用的 invoke 动作不是智能体；只有智能应用才进「智能体」部分。
      if (definition.kind != AppKind.smart) {
        continue;
      }
      final app = managedAppView(definition);
      final appExecutable = _appExecutableOf(entries, definition.key);
      for (final binding in definition.effectiveAgents) {
        try {
          AppAgentExecutable? bundled;
          if (binding.install == AppAgentInstall.bundled) {
            bundled = resolveBundledAgent(
              binding,
              appExecutable: appExecutable,
            );
          }
          var installed = bundled != null;
          var path = bundled?.path ?? '';
          var runnable = bundled?.runnable ?? false;
          final detectExternal =
              binding.install == AppAgentInstall.external ||
              binding.fallbackExternal;
          if (!installed && detectExternal) {
            final options = await _service.loadRuntimeOptions(definition.id);
            final status = await _service.detect(
              app,
              configuredPath: options.executablePath,
            );
            if (status.installed && (status.location ?? '').isNotEmpty) {
              installed = true;
              path = status.location!;
              runnable = _isRunnableAgentPath(path);
            }
          }
          agents.add(
            AppAgentState(
              definition: definition,
              binding: binding,
              subscribed: store?.isSubscribed(definition.id) ?? false,
              installed: installed,
              bundled: bundled != null,
              runnable: runnable,
              executablePath: path,
            ),
          );
        } on Object catch (error, stackTrace) {
          AppLogger.instance.warn(
            _logTag,
            '检测智能体 ${binding.id} 失败',
            error: error,
            stackTrace: stackTrace,
          );
          agents.add(
            AppAgentState(
              definition: definition,
              binding: binding,
              subscribed: store?.isSubscribed(definition.id) ?? false,
              installed: false,
              bundled: false,
              runnable: false,
              error: '$error',
            ),
          );
        }
      }
    }
    return agents;
  }

  String _appExecutableOf(List<AppEntryState> entries, String key) {
    for (final entry in entries) {
      if (entry.definition.key == key) {
        return entry.legacyStatus?.location ?? '';
      }
    }
    return '';
  }

  bool _isRunnableAgentPath(String path) {
    if (!Platform.isWindows) {
      return true;
    }
    final lower = path.toLowerCase();
    return lower.endsWith('.exe') ||
        lower.endsWith('.cmd') ||
        lower.endsWith('.bat');
  }

  /// 分批并行探测安装状态：刷新不会再被逐个应用的探测拖成长时间 loading。
  /// 组件状态：只读安装标记与入口文件，不做安装检测（组件没有系统安装渠道）。
  List<HostComponentStatus> _resolveComponents(
    List<AppDefinition> definitions,
    AppCatalogStore? store,
  ) {
    if (store == null) {
      return const <HostComponentStatus>[];
    }
    return _componentService(store).statuses(definitions);
  }

  HostComponentService _componentService(AppCatalogStore store) {
    return HostComponentService(
      installer: store.portableInstaller,
      platform: store.hostPlatform,
      arch: store.hostArch,
    );
  }

  Future<void> _installComponent(HostComponentStatus component) async {
    final store = widget.appCatalog;
    if (_busy || store == null) {
      return;
    }
    setState(() {
      _busy = true;
      _componentProgress[component.id] = const _ComponentProgress(
        phase: 'download',
        percent: -1,
      );
    });
    try {
      await _componentService(store).install(
        component.definition,
        onProgress: (phase, done, total) {
          if (!mounted) {
            return;
          }
          setState(() {
            _componentProgress[component.id] = _ComponentProgress(
              phase: phase,
              percent: total <= 0 ? -1 : (done * 100 / total).round(),
            );
          });
        },
      );
      if (mounted) {
        context.showAppMessage('已安装「${component.name}」');
      }
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '安装组件 ${component.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppMessage('安装失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _componentProgress.remove(component.id);
        });
        _scheduleReload();
      }
    }
  }

  Future<void> _uninstallComponent(HostComponentStatus component) async {
    final store = widget.appCatalog;
    if (_busy || store == null) {
      return;
    }
    setState(() => _busy = true);
    try {
      await _componentService(store)
          .uninstall(component.definition, registry: store.registry);
      if (!mounted) {
        return;
      }
      context.showAppMessage('已卸载「${component.name}」');
    } on Object catch (error, stackTrace) {
      AppLogger.instance.warn(
        _logTag,
        '卸载组件 ${component.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        context.showAppMessage('卸载失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _scheduleReload();
      }
    }
  }

  Future<List<AppEntryState>> _resolveEntries(
    List<AppDefinition> definitions,
    AppCatalogStore? store,
  ) async {
    final entries = <AppEntryState>[];
    for (
      var start = 0;
      start < definitions.length;
      start += _detectConcurrency
    ) {
      final next = start + _detectConcurrency;
      final end = next < definitions.length ? next : definitions.length;
      final batch = await Future.wait(<Future<AppEntryState>>[
        for (final definition in definitions.sublist(start, end))
          _resolveEntry(definition, store),
      ]);
      entries.addAll(batch);
    }
    return entries;
  }

  Future<AppEntryState> _resolveEntry(
    AppDefinition definition,
    AppCatalogStore? store,
  ) async {
    var status = const AppInstallStatus(installed: false);
    try {
      final options = await _service.loadRuntimeOptions(definition.id);
      status = await _service.detect(
        managedAppView(definition),
        configuredPath: options.executablePath,
      );
    } on Object catch (error, stackTrace) {
      // 单个应用探测失败按未安装处理，不拖累整张网格。
      AppLogger.instance.warn(
        _logTag,
        '检测 ${definition.id} 安装状态失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
    return AppEntryState.resolve(
      definition: definition,
      subscribed: store?.isSubscribed(definition.id) ?? false,
      portableInstalled: store?.isPortableInstalled(definition) ?? false,
      portableSupported: store?.hostArtifactOf(definition) != null,
      legacyStatus: status,
    );
  }

  int _rank(AppEntryState entry) => switch (entry.availability) {
    AppEntryAvailability.installed => 0,
    AppEntryAvailability.installedUnsubscribed => 1,
    AppEntryAvailability.notInstalled => 2,
    AppEntryAvailability.unsupported => 3,
    AppEntryAvailability.unsubscribed => 4,
  };

  int _compareEntries(AppEntryState a, AppEntryState b) {
    final byRank = _rank(a) - _rank(b);
    if (byRank != 0) {
      return byRank;
    }
    final byName = a.definition.name.toLowerCase().compareTo(
      b.definition.name.toLowerCase(),
    );
    return byName != 0 ? byName : a.definition.id.compareTo(b.definition.id);
  }

  AppEntryState? _entryForKey(String key) {
    for (final entry in _entries) {
      if (entry.definition.key == key) {
        return entry;
      }
    }
    return null;
  }

  Future<void> _openDetail(AppEntryState entry) async {
    _detailOpen = true;
    _reloadDebounce?.cancel();
    _reloadDebounce = null;
    await showDialog<void>(
      context: context,
      builder: (_) => AppDetailDialog(
        entry: entry,
        service: _service,
        catalog: widget.appCatalog,
        launchService: _launchService,
        cloudEnabled:
            _cloudInventoryLoaded &&
            !_cloudDisabledAppIds.contains(entry.definition.id),
        onChanged: _handleDetailChanged,
      ),
    );
    _detailOpen = false;
    if (mounted) {
      _scheduleReload(force: true);
    }
  }

  /// 弹窗内订阅 / 安装等动作已完成：弹窗自己会刷新状态，网格等关窗后统一刷新，
  /// 避免弹窗开着时背后来回 loading。
  Future<void> _handleDetailChanged() async {}

  Future<void> _rebuildEnvironment() async {
    final store = widget.appCatalog;
    if (store == null) {
      context.showAppMessage('应用目录不可用，暂时无法重建环境');
      return;
    }
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final changed = await showAppRebuildSheet(context, store: store);
      if (changed && mounted) {
        await _reload(force: true);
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
    final banner = _buildBanner(scheme);
    return Padding(
      padding: AppSpacing.pagePadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PageHeader(
            title: '应用',
            subtitle:
                '公共库按「普通应用 / 智能应用 / 智能体」三部分展示：'
                '应用负责安装与界面，智能体是它的 CLI 入口；'
                '同源产品随桌面端内置，分离产品需要单独安装并登录。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconButton(
                  onPressed: _loading || _busy
                      ? null
                      : () => unawaited(_reload(force: true)),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  tooltip: '重新检测',
                ),
                const SizedBox(width: AppSpacing.sm),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _rebuildEnvironment,
                  icon: const Icon(Icons.replay_rounded, size: 18),
                  label: const Text('重建环境'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          if (banner != null) ...<Widget>[
            banner,
            const SizedBox(height: AppSpacing.md),
          ],
          Expanded(
            child: _loading
                ? const AppSkeletonGrid(
                    count: 6,
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 140,
                      mainAxisSpacing: AppSpacing.lg,
                      crossAxisSpacing: AppSpacing.lg,
                      childAspectRatio: 0.82,
                    ),
                  )
                : _entries.isEmpty && _agents.isEmpty && _components.isEmpty
                ? EmptyState(
                    icon: Icons.apps_outlined,
                    title: '公共应用库为空',
                    message: '还没有可展示的应用定义。登录账号并联网后会拉取公共应用库。',
                    action: FilledButton.tonal(
                      onPressed: () => unawaited(_reload(force: true)),
                      child: const Text('重新加载'),
                    ),
                  )
                : _buildGroupedCatalog(),
          ),
          const SizedBox(height: AppSpacing.sm),
          SizedBox(
            height: 4,
            child: _busy || _refreshing
                ? const LinearProgressIndicator(minHeight: 4)
                : null,
          ),
        ],
      ),
    );
  }

  /// 三部分展示：智能应用（有 GUI）、普通应用、智能体（CLI 入口）。
  ///
  /// 只有 CLI 的智能应用不再重复出现在「智能应用」网格里，而是归到「智能体」；
  /// 同源产品（桌面端内置 CLI）会同时有应用卡片和智能体卡片。
  Widget _buildGroupedCatalog() {
    final visible = <AppEntryState>[
      for (final entry in _entries)
        if (!entry.definition.isAgentOnly) entry,
    ];
    final smart = <AppEntryState>[
      for (final entry in visible)
        if (entry.definition.kind == AppKind.smart) entry,
    ];
    final ordinary = <AppEntryState>[
      for (final entry in visible)
        if (entry.definition.kind != AppKind.smart) entry,
    ];
    final groups = <_AppGroup>[
      if (smart.isNotEmpty)
        _AppGroup(
          title: '智能应用',
          subtitle: '有桌面界面、可搭配智能体；同源产品只注册一条',
          icon: Icons.auto_awesome_outlined,
          entries: smart,
        ),
      if (ordinary.isNotEmpty)
        _AppGroup(
          title: '普通应用',
          subtitle: '本地工具与桌面应用，不直接进入远程对话',
          icon: Icons.widgets_outlined,
          entries: ordinary,
        ),
    ];
    final scheme = Theme.of(context).colorScheme;
    return CustomScrollView(
      slivers: <Widget>[
        for (final group in groups) ...<Widget>[
          SliverToBoxAdapter(child: _buildGroupHeader(group, scheme)),
          SliverPadding(
            padding: const EdgeInsets.only(bottom: AppSpacing.lg),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 140,
                mainAxisSpacing: AppSpacing.lg,
                crossAxisSpacing: AppSpacing.lg,
                childAspectRatio: 0.82,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                final entry = group.entries[index];
                return AppGridTile(
                  entry: entry,
                  onTap: () => unawaited(_openDetail(entry)),
                );
              }, childCount: group.entries.length),
            ),
          ),
        ],
        if (_agents.isNotEmpty)
          SliverToBoxAdapter(child: _buildAgentSection(scheme)),
        if (_components.isNotEmpty)
          SliverToBoxAdapter(child: _buildComponentSection(scheme)),
      ],
    );
  }

  /// 可选系统组件：不进应用网格，按需安装/卸载。
  ///
  /// 组件没有启动入口，页面只负责「装没装、占多大、能不能装」，能力由宿主动作
  /// 在插件里使用（例如 ffmpeg）。
  Widget _buildComponentSection(ColorScheme scheme) {
    final muted = scheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(
            bottom: AppSpacing.sm,
            top: AppSpacing.xs,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.extension_outlined,
                    size: 18,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '可选组件',
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '${_components.length}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                '插件按需调用、不启动的宿主组件；下载后按 sha256 校验，可随时卸载。',
                style: TextStyle(fontSize: AppTextSizes.small, color: muted),
              ),
            ],
          ),
        ),
        for (final component in _components)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: _ComponentTile(
              component: component,
              busy: _busy,
              progress: _componentProgress[component.id],
              onInstall: () => unawaited(_installComponent(component)),
              onUninstall: () => unawaited(_uninstallComponent(component)),
            ),
          ),
        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }

  Widget _buildAgentSection(ColorScheme scheme) {
    final muted = scheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(
            bottom: AppSpacing.sm,
            top: AppSpacing.xs,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.terminal_rounded, size: 18, color: scheme.primary),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '智能体',
                    style: TextStyle(
                      fontSize: AppTextSizes.title,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '${_agents.length}',
                    style: TextStyle(
                      fontSize: AppTextSizes.small,
                      color: muted,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                'CLI 入口：同源产品随桌面端内置，分离产品需要单独安装；'
                '订阅仍按所属应用计算。',
                style: TextStyle(fontSize: AppTextSizes.small, color: muted),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.md,
          children: <Widget>[
            for (final agent in _agents)
              SizedBox(
                width: 300,
                height: 132,
                child: _AgentCard(
                  agent: agent,
                  onTap: () {
                    final entry = _entryForKey(agent.definition.key);
                    if (entry != null) {
                      unawaited(_openDetail(entry));
                    }
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
      ],
    );
  }

  Widget _buildGroupHeader(_AppGroup group, ColorScheme scheme) {
    final muted = scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm, top: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(group.icon, size: 18, color: scheme.primary),
              const SizedBox(width: AppSpacing.xs),
              Text(
                group.title,
                style: TextStyle(
                  fontSize: AppTextSizes.title,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                '${group.entries.length}',
                style: TextStyle(fontSize: AppTextSizes.small, color: muted),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            group.subtitle,
            style: TextStyle(fontSize: AppTextSizes.small, color: muted),
          ),
        ],
      ),
    );
  }

  /// 目录错误与本地异常合成一条警告条；没有问题时返回 null。
  Widget? _buildBanner(ColorScheme scheme) {
    final store = widget.appCatalog;
    final storeError = store?.error ?? '';
    final catalogError = store?.controller?.catalogError ?? '';
    final manifestError = store?.controller?.manifestError ?? '';
    final messages = <String>[
      if (_error != null) '刷新应用状态失败：$_error',
      if (storeError.isNotEmpty) storeError,
      if (catalogError.isNotEmpty) '公共应用库暂不可用：$catalogError',
      if (manifestError.isNotEmpty) '账号清单暂不可用：$manifestError',
    ];
    if (messages.isEmpty) {
      return null;
    }
    final warning = AppColors.warning(scheme);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadii.sm),
      ),
      child: Text(
        messages.join(' '),
        style: TextStyle(fontSize: AppTextSizes.small, color: warning),
      ),
    );
  }
}

/// 一张智能体入口卡片。
class _AgentCard extends StatelessWidget {
  const _AgentCard({required this.agent, required this.onTap});

  final AppAgentState agent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(
      fontSize: AppTextSizes.caption,
      color: scheme.onSurfaceVariant,
    );
    final statusColor = agent.usable ? scheme.primary : scheme.onSurfaceVariant;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: agent.usable
              ? scheme.primary.withValues(alpha: 0.45)
              : scheme.outlineVariant,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    AppIconTile(
                      appId: agent.definition.id,
                      name: agent.definition.name,
                      iconUrl: agent.definition.icon,
                      dimmed: !agent.usable,
                      size: 32,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            agent.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: AppTextSizes.title,
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${agent.definition.name} · ${agent.installLabel}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                      ),
                      child: Text(
                        agent.statusLabel,
                        style: TextStyle(
                          fontSize: AppTextSizes.caption,
                          fontWeight: FontWeight.w600,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Expanded(
                  child: Text(
                    agent.executablePath.isEmpty
                        ? agent.loginLabel
                        : '${agent.executablePath}\n${agent.loginLabel}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.sell_outlined,
                      size: 12,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: Text(
                        agent.subscribed ? '已订阅' : '未订阅',
                        style: muted,
                      ),
                    ),
                    Text(
                      '查看应用',
                      style: TextStyle(
                        fontSize: AppTextSizes.caption,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一页里的一个类型分组。
class _AppGroup {
  const _AppGroup({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.entries,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final List<AppEntryState> entries;
}

/// 一行可选组件：名称、版本/状态、安装或卸载；安装中显示进度。
class _ComponentTile extends StatelessWidget {
  const _ComponentTile({
    required this.component,
    required this.busy,
    required this.onInstall,
    required this.onUninstall,
    this.progress,
  });

  final HostComponentStatus component;
  final bool busy;
  final VoidCallback onInstall;
  final VoidCallback onUninstall;

  /// 安装进度；为空表示没有在安装。
  final _ComponentProgress? progress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurfaceVariant;
    final sizeText = component.sizeBytes > 0
        ? ' · ${_formatBytes(component.sizeBytes)}'
        : '';
    final installProgress = progress;
    final statusText = installProgress == null
        ? '${component.statusLabel}$sizeText'
        : installProgress.label;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(AppRadii.md),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.memory_outlined, size: 20, color: muted),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  component.definition.name,
                  style: TextStyle(
                    fontSize: AppTextSizes.body,
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  statusText,
                  style: TextStyle(fontSize: AppTextSizes.small, color: muted),
                ),
                if (installProgress != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.xxs),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.xs),
                    child: LinearProgressIndicator(
                      minHeight: 4,
                      value: installProgress.percent < 0
                          ? null
                          : installProgress.percent / 100,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (installProgress != null)
            const Padding(
              padding: EdgeInsets.only(left: AppSpacing.sm),
              child: SizedBox.square(
                dimension: AppSpacing.lg,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (component.installed)
            TextButton(
              onPressed: busy ? null : onUninstall,
              child: const Text('卸载'),
            )
          else if (component.supported)
            FilledButton.tonal(
              onPressed: busy ? null : onInstall,
              child: Text(sizeText.isEmpty ? '安装' : '安装$sizeText'),
            ),
        ],
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).round()} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).round()} KB';
    }
    return '$bytes B';
  }
}

/// 一次组件安装的进度：阶段名与百分比（-1 表示总大小未知）。
final class _ComponentProgress {
  const _ComponentProgress({required this.phase, required this.percent});

  final String phase;
  final int percent;

  String get label {
    final phaseText = switch (phase) {
      'verify' => '校验中',
      'download' => '下载中',
      _ => '安装中',
    };
    if (percent < 0) {
      return phaseText;
    }
    return '$phaseText $percent%';
  }
}
