import 'dart:async';

import 'package:lgroup_app_kit/core/app_colors.dart';
import 'package:lgroup_app_kit/core/app_feedback.dart';
import 'package:lgroup_app_kit/core/app_logger.dart';
import 'package:lgroup_app_kit/core/design_tokens.dart';
import 'package:lgroup_app_kit/services/apps/app_catalog_store.dart';
import 'package:lgroup_app_kit/services/apps/app_entry_state.dart';
import 'package:lgroup_app_kit/services/apps/app_launch_service.dart';
import 'package:lgroup_app_kit/services/apps/app_manager_service.dart';
import 'package:lgroup_app_kit/services/chat/account_controller.dart';
import 'package:lgroup_app_kit/services/chat/inventory_service.dart';
import 'package:lgroup_app_kit/services/plugins/plugin_install_watch.dart';
import 'package:lgroup_app_kit/widgets/app_skeleton.dart';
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

  /// 安装检测一次并行探测的应用数；太多会同时拉起过多子进程。
  static const int _detectConcurrency = 6;

  late final AppManagerService _service = widget.service;
  late final InventoryService _inventory = InventoryService(
    dataDirectory: _service.dataDirectory,
  );

  /// 账号层启用清单：跨设备同步「允许调用哪些应用」。
  Set<String> _cloudEnabledAppIds = const <String>{};

  List<AppEntryState> _entries = const <AppEntryState>[];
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
  void _scheduleReload() {
    if (_detailOpen) {
      return;
    }
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(const Duration(milliseconds: 180), () {
      _reloadDebounce = null;
      if (mounted) {
        unawaited(_reload());
      }
    });
  }

  Future<void> _reload() async {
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
      final inventory = await _inventory.load(refresh: true);
      final definitions = store?.libraryLatest ?? const <AppDefinition>[];
      final entries = await _resolveEntries(definitions, store);
      entries.sort(_compareEntries);
      if (!mounted || generation != _reloadGeneration) {
        return;
      }
      setState(() {
        _entries = List<AppEntryState>.unmodifiable(entries);
        _cloudEnabledAppIds = inventory?.enabledAppIds ?? const <String>{};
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

  /// 分批并行探测安装状态：刷新不会再被逐个应用的探测拖成长时间 loading。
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
        cloudEnabled: _cloudEnabledAppIds.contains(entry.definition.id),
        onChanged: _handleDetailChanged,
      ),
    );
    _detailOpen = false;
    if (mounted) {
      _scheduleReload();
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
        await _reload();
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
                '公共库的应用都在这里，图标灰显表示未订阅或未安装；'
                '点开可查看详情、订阅与安装。安装与运行选项只在本机生效，'
                '机器人只调用已订阅应用。',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconButton(
                  onPressed: _loading || _busy
                      ? null
                      : () => unawaited(_reload()),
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
                ? const AppSkeletonGrid(count: 6, itemHeight: 112)
                : _entries.isEmpty
                ? EmptyState(
                    icon: Icons.apps_outlined,
                    title: '公共应用库为空',
                    message: '还没有可展示的应用定义。登录账号并联网后会拉取公共应用库。',
                    action: FilledButton.tonal(
                      onPressed: () => unawaited(_reload()),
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

  /// 按应用类型分组展示：智能应用（自带 LLM 能力，可搭配远程分身对话）在前，
  /// 普通应用在后；类型来自签名定义，客户端不能改。
  Widget _buildGroupedCatalog() {
    final smart = <AppEntryState>[
      for (final entry in _entries)
        if (entry.definition.kind == AppKind.smart) entry,
    ];
    final ordinary = <AppEntryState>[
      for (final entry in _entries)
        if (entry.definition.kind != AppKind.smart) entry,
    ];
    final groups = <_AppGroup>[
      if (smart.isNotEmpty)
        _AppGroup(
          title: '智能应用',
          subtitle: '内置 LLM 能力，可搭配远程分身对话',
          icon: Icons.auto_awesome_outlined,
          entries: smart,
        ),
      if (ordinary.isNotEmpty)
        _AppGroup(
          title: '普通应用',
          subtitle: '本地工具与应用，不参与远程分身对话',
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
