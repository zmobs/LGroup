import 'dart:async';
import 'dart:io';

import 'package:lgroup_module_core/lgroup_module_core.dart'
    show
        DashboardPanelInfo,
        DashboardPanelPrefs,
        DashboardPanelStore,
        DashboardSnapshotDocument,
        ModuleSnapshotStore;
import 'package:lgroup_reminder_core/lgroup_reminder_core.dart'
    show moduleDataRoot;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/app_logger.dart';
import '../../../data/app_config.dart';
import '../../task/models/task_outcome.dart';
import '../../task/scheduler/task_scheduler.dart';
import '../domain/dashboard_data_source.dart';
import '../domain/dashboard_metric.dart';
import '../domain/dashboard_panel.dart';
import '../domain/dashboard_refresh_result.dart';
import '../domain/dashboard_snapshot.dart';
import 'panel_scheduler.dart';
import 'vision_service.dart';

/// 「数据大盘」模块的应用服务：目录、顶部曝光位、数据源生命周期与快照汇总。
///
/// 页面固定展示全部可用面板；顶部实时面板的选择与顺序是账号级配置，存在
/// 模块数据目录的 `dashboard_panels.json`（`DashboardPanelStore`），最多
/// [maxWidgets] 个，并经账号同步通道跨设备一致。数据采集按数据源拆开：
///
/// - 拉取型数据源注册到任务模块，按间隔刷新并写执行记录；
/// - 流式数据源只随页面/顶部挂载 `start` / `stop`，不注册任务。
class DashboardService extends ChangeNotifier {
  DashboardService({
    AppConfig? config,
    DashboardPanelStore? panelStore,
    List<DashboardPanel>? panels,
    Map<String, DashboardDataSource>? dataSources,
    TaskScheduler? scheduler,
    PanelScheduler? panelScheduler,
  }) : _config = config ?? AppConfig.instance,
       _injectedPanelStore = panelStore,
       _panelOverrides = panels,
       _dataSourceOverrides = dataSources {
    _panelScheduler =
        panelScheduler ??
        PanelScheduler(
          scheduler: scheduler ?? TaskScheduler.instance,
          onRefresh: _refreshAll,
        );
  }

  /// 组合根在启动时注入的面板目录与数据源。
  ///
  /// 注册表需要引用具体页面组件，属于组合层；服务层只持有数据，不再直接
  /// 反向依赖界面层。
  static List<DashboardPanel> _registeredPanels = const <DashboardPanel>[];
  static Map<String, DashboardDataSource> _registeredDataSources =
      const <String, DashboardDataSource>{};

  /// 由组合根（`main.dart`）在 `runApp` 之前调用一次。
  static void registerCatalog({
    required List<DashboardPanel> panels,
    Map<String, DashboardDataSource> dataSources =
        const <String, DashboardDataSource>{},
  }) {
    _registeredPanels = panels;
    _registeredDataSources = dataSources;
  }

  static final DashboardService instance = DashboardService();

  /// 插件配置保存后请求卡片重新取一次状态。
  ///
  /// 卡片宿主监听服务通知；收到后除了同步指标，还会补跑一次 tick 动作，
  /// 这样设置页改完配色不必等下一个刷新周期。
  void notifyUiChanged() {
    notifyListeners();
  }

  /// 插件安装/卸载后替换面板目录。
  ///
  /// 保留用户已选的顶部顺序，把新出现且有位置的面板补到末尾；本次目录变化
  /// 中被移除的面板从顶部槽位清理。测试注入的固定目录（`panels` 构造参数）优先。
  Future<void> applyCatalog({
    required List<DashboardPanel> panels,
    Map<String, DashboardDataSource> dataSources =
        const <String, DashboardDataSource>{},
  }) async {
    if (_panelOverrides != null) {
      return;
    }
    _registeredDataSources = dataSources;
    final sorted = List<DashboardPanel>.of(panels)
      ..sort((a, b) {
        final priority = a.priority.compareTo(b.priority);
        return priority != 0 ? priority : a.id.compareTo(b.id);
      });
    _registeredPanels = List<DashboardPanel>.unmodifiable(sorted);
    final allowed = <String>{for (final panel in sorted) panel.id};
    final nextStored = _mergeCatalogSelection(sorted, allowed);
    _knownCatalogIds = allowed;
    final storedChanged =
        nextStored.join('\u0000') != _storedHomePanelIds.join('\u0000');
    _storedHomePanelIds = List.unmodifiable(nextStored);
    _homePanelIds = _visibleFromStored();
    notifyListeners();
    if (_loaded) {
      await _syncSources();
      _syncScheduler();
      // 有已保存选择时才把清理 / 补位落盘；从未保存过（只是默认展示）
      // 写盘会把默认值当成用户配置同步出去。
      if (_hasStoredSelection && storedChanged) {
        await _persistHomePanelSelection(_storedHomePanelIds);
      }
    }
  }

  /// 目录变化后更新存储里的面板选择：只清理本次目录变化中明确被移除的 id
  /// （插件卸载）；本机从未安装、由别的设备同步来的面板 id 保留，避免反向
  /// 把别人的选择删掉。新面板按旧语义补到末尾，不超过 [maxWidgets]。
  List<String> _mergeCatalogSelection(
    List<DashboardPanel> sorted,
    Set<String> allowed,
  ) {
    final previousCatalog = _knownCatalogIds;
    final removed = previousCatalog == null
        ? const <String>{}
        : previousCatalog.difference(allowed);
    final next = <String>[
      for (final id in _storedHomePanelIds)
        if (!removed.contains(id)) id,
    ];
    for (final panel in sorted) {
      if (next.length >= maxWidgets) {
        break;
      }
      if (!next.contains(panel.id)) {
        next.add(panel.id);
      }
    }
    return next;
  }

  /// 主界面顶部固定展示的面板数量。
  static const int maxWidgets = 4;

  /// 页面默认优先展示的面板数量；不是硬上限，全部面板始终可见。
  static const int maxDashboardWidgets = 12;

  /// 默认优先展示数量，语义别名。
  static const int defaultVisiblePanels = maxDashboardWidgets;

  static const int defaultRefreshMinutes = 5;
  static const List<int> refreshMinuteOptions = [1, 5, 15, 30, 60];

  static const String triggerTimer = '定时刷新';
  static const String triggerManual = '手动刷新';
  static const String triggerSettings = '面板设置';
  static const String triggerStartup = '面板加载';

  final AppConfig _config;
  final DashboardPanelStore? _injectedPanelStore;
  DashboardPanelStore? _panelStore;
  Directory? _moduleDirectory;

  /// 本机保存顶部面板选择后的回调（宿主用来触发账号同步防抖推送）。
  VoidCallback? onHomePanelsChanged;

  /// 构造时注入的目录（测试用）；生产路径传 null，读取时才用已注册的目录。
  ///
  /// 不能在构造时就把 `_registeredPanels` 固化下来：组合根 `DashboardCatalog.install`
  /// 晚于 `DashboardService.instance` 的首次访问（远程机器人构造 `BotCapabilities`
  /// 时会提前触发单例），提前取值会让面板目录永远为空。
  final List<DashboardPanel>? _panelOverrides;

  final Map<String, DashboardDataSource>? _dataSourceOverrides;

  List<DashboardPanel> get _catalogPanels =>
      _panelOverrides ?? _registeredPanels;

  Map<String, DashboardDataSource> get _catalogDataSources =>
      _dataSourceOverrides ?? _registeredDataSources;
  late final PanelScheduler _panelScheduler;
  VisionService? _vision;
  late final ModuleSnapshotStore _snapshotStore = ModuleSnapshotStore(
    _config.rootDirectory,
  );

  /// 已保存的顶部面板选择（含本机目录里不存在的面板 id）；为 null 表示从
  /// 未保存过，展示走默认前几个面板且不落盘。
  List<String> _storedHomePanelIds = const [];
  bool _hasStoredSelection = false;

  /// 上一次生效的面板目录 id 集合，用于识别本次被卸载的面板。
  Set<String>? _knownCatalogIds;

  List<String> _homePanelIds = const [];
  bool _loaded = false;
  Future<void>? _loadFuture;

  bool _autoRefresh = true;
  int _refreshMinutes = defaultRefreshMinutes;
  int _attachedPanels = 0;
  DateTime? _lastRefresh;
  bool _refreshing = false;

  /// 手动/启动刷新正在进行（含等待任务调度器写记录的阶段），防止重复发起。
  bool _refreshInFlight = false;
  Map<String, DashboardRefreshResult> _results = const {};
  Map<String, DashboardMetric> _metrics = const {};
  final Set<String> _startedSources = <String>{};
  final Map<String, VoidCallback> _sourceListeners = <String, VoidCallback>{};
  final Set<String> _streamRefreshing = <String>{};

  bool get loaded => _loaded;

  bool get autoRefresh => _autoRefresh;

  int get refreshMinutes => _refreshMinutes;

  bool get refreshing => _refreshing;

  /// 主界面或大盘页当前是否挂载着面板。
  bool get attached => _attachedPanels > 0;

  /// 最近一次刷新完成的时间，未刷新过返回 null。
  DateTime? get lastRefresh => _lastRefresh;

  /// 下一次自动刷新的时间；未注册刷新任务时为 null。
  DateTime? get nextRefreshAt =>
      _vision?.nextDueAt ?? _panelScheduler.nextRunAt;

  /// 大盘页面与规则读取常驻千里眼服务；未接入时为 null（测试与兼容路径）。
  VisionService? get vision => _vision;

  /// 接入常驻千里眼服务。为空时保留旧的 PanelScheduler 行为（测试与兼容路径）。
  void attachVision(VisionService vision) {
    if (identical(_vision, vision)) {
      return;
    }
    _vision?.removeListener(_onVisionChanged);
    _vision = vision;
    vision.addListener(_onVisionChanged);
    _onVisionChanged();
  }

  /// 规则引用的指标发生变化时，把需求同步给千里眼。
  void setVisionRuleMetricIds(Iterable<String> metricIds) {
    _vision?.setRuleMetricIds(metricIds);
  }

  void _onVisionChanged() {
    final vision = _vision;
    if (vision == null) {
      return;
    }
    _metrics = vision.dashboardMetrics;
    _results = vision.dashboardResults;
    _lastRefresh = vision.lastRefresh;
    notifyListeners();
  }

  /// 所有可用面板，按 priority 稳定排序；页面固定展示全部。
  List<DashboardPanel> get availablePanels {
    final sorted = List<DashboardPanel>.of(_catalogPanels);
    sorted.sort((a, b) {
      final priority = a.priority.compareTo(b.priority);
      return priority != 0 ? priority : a.id.compareTo(b.id);
    });
    return List.unmodifiable(sorted);
  }

  /// 数据大盘页面展示的全部面板；保留旧名称供现有调用方过渡。
  List<DashboardPanel> get pagePanels => availablePanels;

  /// 兼容旧调用：页面不再做选择，返回全部面板。
  List<DashboardPanel> get selectedPanels => pagePanels;

  /// 兼容旧调用：返回页面全部面板 id。
  List<String> get selectedIds => [for (final panel in pagePanels) panel.id];

  /// 顶部实时面板 id，最多 [maxWidgets] 个。
  List<String> get homePanelIds => List.unmodifiable(_homePanelIds);

  /// 主界面顶部展示的面板：按用户独立选择，不再取页面列表前 4 个。
  List<DashboardPanel> get homePanels {
    final byId = {for (final panel in availablePanels) panel.id: panel};
    return [
      for (final id in _homePanelIds)
        if (byId[id] != null) byId[id]!,
    ];
  }

  /// 最近一次刷新得到的指标（指标 id → 指标）。
  Map<String, DashboardMetric> get metrics => Map.unmodifiable(_metrics);

  /// 某个面板声明并可用的指标。
  Map<String, DashboardMetric> metricsForPanel(DashboardPanel panel) {
    if (panel.metricIds.isEmpty) {
      return const {};
    }
    return {
      for (final id in panel.metricIds)
        if (_metrics[id] != null) id: _metrics[id]!,
    };
  }

  /// 供首页与数据大盘页共享的只读快照。
  DashboardSnapshot get snapshot => DashboardSnapshot(
    panels: pagePanels,
    homePanels: homePanels,
    lastRefresh: _lastRefresh,
    nextRefreshAt: nextRefreshAt,
    results: Map.unmodifiable(_results),
    metrics: Map.unmodifiable(_metrics),
    refreshing: _refreshing,
  );

  /// 页面展示的全部面板对应的数据源，去重后保留声明顺序。
  List<DashboardDataSource> get _activeSources {
    final ids = <String>{};
    final sources = <DashboardDataSource>[];
    for (final panel in pagePanels) {
      final sourceId = panel.dataSourceId;
      if (sourceId == null || !ids.add(sourceId)) {
        continue;
      }
      final source = _catalogDataSources[sourceId];
      if (source != null) {
        sources.add(source);
      }
    }
    return sources;
  }

  List<DashboardDataSource> get _pullSources => [
    for (final source in _activeSources)
      if (source.isPull) source,
  ];

  Future<void> load() {
    if (_loaded) {
      return Future.value();
    }
    return _loadFuture ??= _load();
  }

  Future<void> _load() async {
    try {
      final stored = await _readStoredHomePanelIds();
      _setStoredSelection(stored);
      _autoRefresh = await _config.readDashboardAutoRefresh();
      _refreshMinutes = normalizeRefreshMinutes(
        await _config.readDashboardRefreshMinutes(),
      );
      _loaded = true;
    } finally {
      _loadFuture = null;
      notifyListeners();
    }
  }

  /// 账号切换 / 数据目录切换 / 恢复备份后，把顶部面板配置重绑到新的模块目录。
  ///
  /// 测试注入的 [DashboardPanelStore]（内存替身）不跟随目录切换。
  Future<void> updateDirectory(Directory directory) async {
    _moduleDirectory = directory;
    await _vision?.updateDirectory(directory);
    if (_injectedPanelStore == null) {
      await _panelStore?.setDirectory(directory);
    }
    if (!_loaded) {
      return;
    }
    final stored = await _readStoredHomePanelIds();
    _setStoredSelection(stored);
    notifyListeners();
    await _syncSources();
    _syncScheduler();
    if (_attachedPanels > 0) {
      unawaited(refreshNow(trigger: triggerSettings));
    }
  }

  /// 账号同步把远端合并结果落盘后调用：按新的选择刷新展示与数据源。
  ///
  /// [stored] 为 false 表示远端没有这条配置（从未配置或已删除），按默认
  /// 前几个面板展示且不写盘，避免把默认值当成用户配置再推回服务端。
  Future<void> applySyncedHomePanelIds(
    List<String> ids, {
    bool stored = true,
  }) async {
    _setStoredSelection(stored ? ids : null);
    notifyListeners();
    if (!_loaded) {
      return;
    }
    await _syncSources();
    _syncScheduler();
    if (_attachedPanels > 0) {
      unawaited(refreshNow(trigger: triggerSettings));
    }
  }

  DashboardPanelStore _ensurePanelStore() {
    final injected = _injectedPanelStore;
    if (injected != null) {
      return injected;
    }
    return _panelStore ??= DashboardPanelStore(
      _moduleDirectory ?? moduleDataRoot(_config.rootDirectory),
      onError: (message, error, stackTrace) => AppLogger.instance.error(
        'Dashboard',
        message,
        error: error,
        stackTrace: stackTrace,
      ),
    );
  }

  /// 读取模块存储里的顶部面板选择；`null` 表示从未保存过。
  ///
  /// 旧版顶部面板选择存在 `config.json`（`dashboardHomePanelIds` / 更早的
  /// `dashboardPlugins`）：首次读到模块存储为空时一次性迁入并清掉旧键，避免
  /// 之后切换账号时把本机旧选择带进别的账号。
  Future<List<String>?> _readStoredHomePanelIds() async {
    final store = _ensurePanelStore();
    final prefs = await store.load();
    if (prefs != null) {
      return prefs.homePanelIds;
    }
    final legacyHome = await _config.readDashboardHomePanelIds();
    final legacy = legacyHome.isNotEmpty
        ? legacyHome
        : await _config.readDashboardPluginIds();
    if (legacy.isEmpty) {
      return null;
    }
    await store.save(DashboardPanelPrefs(homePanelIds: legacy));
    await _config.clearDashboardPanelSelection();
    return legacy;
  }

  void _setStoredSelection(List<String>? stored) {
    _hasStoredSelection = stored != null;
    _storedHomePanelIds = List.unmodifiable(stored ?? const <String>[]);
    _homePanelIds = _visibleFromStored();
  }

  /// 顶部展示的可见面板 id：已保存选择按本机目录过滤；从未保存时默认取
  /// 页面按优先级排序的前 [maxWidgets] 个；保存的选择全在本机不存在时同样
  /// 回退默认展示（不写回，保留别的设备的面板 id）。
  List<String> _visibleFromStored() {
    if (!_hasStoredSelection) {
      return pagePanels.take(maxWidgets).map((panel) => panel.id).toList();
    }
    if (_storedHomePanelIds.isEmpty) {
      return const <String>[];
    }
    final normalized = normalizeSelection(
      _storedHomePanelIds,
      allowed: _catalogPanels.map((panel) => panel.id),
      max: maxWidgets,
    );
    return normalized.isNotEmpty
        ? normalized
        : pagePanels.take(maxWidgets).map((panel) => panel.id).toList();
  }

  Future<void> _persistHomePanelSelection(List<String> ids) async {
    _hasStoredSelection = true;
    _storedHomePanelIds = List.unmodifiable(ids);
    await _ensurePanelStore().save(DashboardPanelPrefs(homePanelIds: ids));
    onHomePanelsChanged?.call();
  }

  /// 兼容旧调用：选择顶部实时面板，最多 [maxWidgets] 个。
  Future<void> setPanelIds(Iterable<String> ids) => setHomePanelIds(ids);

  Future<void> setHomePanelIds(Iterable<String> ids) async {
    final normalized = normalizeSelection(
      ids,
      allowed: _catalogPanels.map((panel) => panel.id),
      max: maxWidgets,
    );
    _homePanelIds = normalized;
    _hasStoredSelection = true;
    _storedHomePanelIds = List.unmodifiable(normalized);
    _loaded = true;
    notifyListeners();
    await _persistHomePanelSelection(normalized);
    await _syncSources();
    _syncScheduler();
    if (_attachedPanels > 0) {
      unawaited(refreshNow(trigger: triggerSettings));
    }
  }

  Future<void> setAutoRefresh(bool enabled) async {
    if (_autoRefresh == enabled) {
      return;
    }
    _autoRefresh = enabled;
    notifyListeners();
    _syncScheduler();
    await _config.writeDashboardAutoRefresh(enabled);
    if (enabled && _attachedPanels > 0) {
      unawaited(refreshNow(trigger: triggerSettings));
    }
  }

  Future<void> setRefreshMinutes(int minutes) async {
    final normalized = normalizeRefreshMinutes(minutes);
    if (_refreshMinutes == normalized) {
      return;
    }
    _refreshMinutes = normalized;
    notifyListeners();
    _syncScheduler();
    await _config.writeDashboardRefreshMinutes(normalized);
  }

  /// 首页面板/大盘页挂载后开始采集；全部卸载后停止，避免后台无意义请求。
  void attach() {
    _attachedPanels++;
    unawaited(_ensureStarted());
  }

  void detach() {
    if (_attachedPanels > 0) {
      _attachedPanels--;
    }
    if (_attachedPanels == 0) {
      if (_vision != null) {
        _vision!.setVisiblePoints(const <String>[]);
      } else {
        _panelScheduler.cancel();
      }
      unawaited(_stopSources());
    }
    // 分栏换屏/页面卸载会在树锁定阶段调用 detach，同步 notify 会让
    // ListenableBuilder 在锁定期间 markNeedsBuild；延到帧后再通知。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => notifyListeners());
    } else {
      notifyListeners();
    }
  }

  Future<void> _ensureStarted() async {
    await load();
    if (_attachedPanels <= 0) {
      return;
    }
    _syncScheduler();
    await _syncSources();
    if (_lastRefresh == null) {
      await refreshNow(trigger: triggerStartup);
    }
  }

  /// 立即刷新所有拉取型数据源。
  ///
  /// 执行记录由任务调度器在分发时统一写入，这里不直接调用任务中心。
  Future<void> refreshNow({String trigger = triggerManual}) async {
    if (_refreshInFlight) {
      return;
    }
    _refreshInFlight = true;
    try {
      await load();
      final vision = _vision;
      if (vision != null) {
        _refreshing = true;
        notifyListeners();
        try {
          await vision.refreshAll(onlyVisible: false);
          _onVisionChanged();
        } finally {
          _refreshing = false;
          notifyListeners();
        }
        return;
      }
      if (_pullSources.isEmpty) {
        _lastRefresh = DateTime.now();
        notifyListeners();
        return;
      }
      _refreshing = true;
      notifyListeners();
      try {
        await _panelScheduler.runOnce(trigger);
      } finally {
        _refreshing = false;
        notifyListeners();
      }
    } finally {
      _refreshInFlight = false;
    }
  }

  /// 任务调度器到点调用的刷新实现；返回值决定执行记录的成功/失败。
  Future<TaskOutcome> _refreshAll(String trigger) async {
    final vision = _vision;
    if (vision != null) {
      _refreshing = true;
      notifyListeners();
      try {
        await vision.refreshAll(onlyVisible: true);
        _onVisionChanged();
        final results = vision.dashboardResults;
        final failed = results.values.where((result) => !result.ok).length;
        return failed == 0
            ? const TaskOutcome.succeeded(detail: '千里眼刷新完成')
            : TaskOutcome.failed(detail: '千里眼有 $failed 个观测点失败');
      } finally {
        _refreshing = false;
        notifyListeners();
      }
    }
    final sources = _pullSources;
    if (sources.isEmpty) {
      _lastRefresh = DateTime.now();
      notifyListeners();
      return const TaskOutcome.succeeded(detail: '没有拉取型面板');
    }

    _refreshing = true;
    notifyListeners();
    final stopwatch = Stopwatch()..start();
    try {
      final entries = await Future.wait([
        for (final source in sources) _refreshSource(source),
      ]);
      _lastRefresh = DateTime.now();
      _results = {
        ..._results,
        for (final entry in entries) entry.key: entry.value,
      };
      // 保留流式数据源刚写入的指标，拉取刷新只覆盖自己负责的那部分。
      final metrics = <String, DashboardMetric>{..._metrics};
      for (final entry in entries) {
        metrics.addAll(entry.value.metrics);
      }
      _metrics = metrics;
      final failedCount = entries.where((entry) => !entry.value.ok).length;
      final details = <String>[
        '$trigger · ${entries.length} 个数据源 · 耗时 '
            '${stopwatch.elapsed.inMilliseconds} ms',
        // Future.wait 保序，所以按下标取对应数据源的标题（给人看的名称），
        // 不用 source.id 这种技术标识。
        for (var index = 0; index < entries.length; index++)
          '${sources[index].title} ${_brief(entries[index].value.summary)}',
      ];
      final detail = details.join(' · ');
      return failedCount == 0
          ? TaskOutcome.succeeded(detail: detail)
          : TaskOutcome.failed(detail: detail);
    } finally {
      _refreshing = false;
      notifyListeners();
      unawaited(_exportSnapshot());
    }
  }

  /// 设置保存后等场景即时刷新单个数据源，不经过任务调度器、不写执行记录。
  ///
  /// 与流式数据源收到通知后的增量更新走同一份指标快照；网络或采集失败
  /// 同样写进 `results`，卡片通过 `state.result` 展示错误。
  Future<void> refreshDataSource(String sourceId) async {
    final vision = _vision;
    if (vision != null && vision.pointFor(sourceId) != null) {
      await vision.refreshPoint(sourceId);
      _onVisionChanged();
      return;
    }
    final source = _catalogDataSources[sourceId];
    if (source == null) {
      return;
    }
    try {
      final result = await source.refresh();
      _metrics = <String, DashboardMetric>{..._metrics, ...result.metrics};
      _results = <String, DashboardRefreshResult>{
        ..._results,
        sourceId: result,
      };
      _lastRefresh = DateTime.now();
    } catch (error) {
      final result = DashboardRefreshResult.failure('$error');
      _results = <String, DashboardRefreshResult>{
        ..._results,
        sourceId: result,
      };
      AppLogger.instance.warn('Dashboard', '刷新数据源 $sourceId 失败', error: error);
    }
    notifyListeners();
    unawaited(_exportSnapshot());
  }

  /// 单个数据源的失败不应中断整轮刷新，否则其余数据源拿不到数据。
  Future<MapEntry<String, DashboardRefreshResult>> _refreshSource(
    DashboardDataSource source,
  ) async {
    try {
      return MapEntry(source.id, await source.refresh());
    } catch (error) {
      AppLogger.instance.warn(
        'Dashboard',
        '数据源 ${source.id} 刷新失败',
        error: error,
      );
      return MapEntry(source.title, DashboardRefreshResult.failure('$error'));
    }
  }

  /// 按当前选中面板启停数据源；流式数据源的订阅只在这里管理。
  Future<void> _syncSources() async {
    if (_attachedPanels <= 0) {
      await _stopSources();
      return;
    }
    final active = <DashboardDataSource>[
      for (final source in _activeSources)
        if (_vision == null || !source.isPull) source,
    ];
    final activeIds = {for (final source in active) source.id};
    for (final sourceId in _startedSources.toList()) {
      if (activeIds.contains(sourceId)) {
        continue;
      }
      _startedSources.remove(sourceId);
      await _stopSource(sourceId);
    }
    for (final source in active) {
      if (!_startedSources.add(source.id)) {
        continue;
      }
      try {
        await source.start();
        if (!source.isPull) {
          // 流式数据源不进任务调度器，靠监听自己的通知把指标写进同一份快照；
          // 规则引擎只消费快照，不需要知道数据来自拉取还是推送。
          void listener() => unawaited(_refreshStreamSource(source));
          source.listenable.addListener(listener);
          _sourceListeners[source.id] = listener;
        }
      } catch (error) {
        AppLogger.instance.warn(
          'Dashboard',
          '启动数据源 ${source.id} 失败',
          error: error,
        );
      }
    }
  }

  /// 流式数据源通知到达时刷新它的指标片段，不触发全量拉取。
  Future<void> _refreshStreamSource(DashboardDataSource source) async {
    if (!_startedSources.contains(source.id) ||
        !_streamRefreshing.add(source.id)) {
      return;
    }
    try {
      final result = await source.refresh();
      if (!_startedSources.contains(source.id)) {
        return;
      }
      final metrics = <String, DashboardMetric>{..._metrics}
        ..addAll(result.metrics);
      _metrics = metrics;
      _results = {..._results, source.id: result};
      _lastRefresh = DateTime.now();
      notifyListeners();
      unawaited(_exportSnapshot());
    } catch (error) {
      AppLogger.instance.warn(
        'Dashboard',
        '流式数据源 ${source.id} 采样失败',
        error: error,
      );
    } finally {
      _streamRefreshing.remove(source.id);
    }
  }

  Future<void> _stopSources() async {
    final ids = _startedSources.toList();
    _startedSources.clear();
    for (final sourceId in ids) {
      await _stopSource(sourceId);
    }
  }

  Future<void> _stopSource(String sourceId) async {
    final listener = _sourceListeners.remove(sourceId);
    if (listener != null) {
      _catalogDataSources[sourceId]?.listenable.removeListener(listener);
    }
    try {
      await _catalogDataSources[sourceId]?.stop();
    } catch (error) {
      AppLogger.instance.warn('Dashboard', '停止数据源 $sourceId 失败', error: error);
    }
  }

  /// 把拉取型刷新任务同步到调度器：只在挂载、开启自动刷新且存在拉取型
  /// 数据源时保留任务。
  void _syncScheduler() {
    final vision = _vision;
    if (vision != null) {
      final visible = <String>{};
      if (_attachedPanels > 0 && _autoRefresh) {
        for (final panel in pagePanels) {
          final sourceId = panel.dataSourceId;
          if (sourceId != null &&
              (_catalogDataSources[sourceId]?.isPull ?? false)) {
            visible.add(sourceId);
          }
        }
      }
      vision.setVisiblePoints(visible);
      _panelScheduler.cancel();
      return;
    }
    final pullSources = _pullSources;
    if (_attachedPanels <= 0 || !_autoRefresh || pullSources.isEmpty) {
      _panelScheduler.cancel();
      return;
    }
    _panelScheduler.schedule(interval: _intervalFor(pullSources));
  }

  Duration _intervalFor(List<DashboardDataSource> pullSources) {
    var interval = Duration(minutes: _refreshMinutes);
    for (final source in pullSources) {
      final override = source.refreshInterval;
      if (override != null && override < interval) {
        interval = override;
      }
    }
    if (interval <= Duration.zero) {
      interval = Duration(minutes: _refreshMinutes);
    }
    return interval;
  }

  /// 导出 CLI 只读快照；失败只告警，不影响页面刷新。
  Future<void> _exportSnapshot() async {
    try {
      final document = DashboardSnapshotDocument(
        generatedAt: DateTime.now(),
        lastRefresh: _lastRefresh,
        nextRefreshAt: nextRefreshAt,
        refreshing: _refreshing,
        panels: <DashboardPanelInfo>[
          for (final panel in pagePanels)
            DashboardPanelInfo(
              id: panel.id,
              title: panel.title,
              description: panel.description,
              group: panel.group,
              ownerId: panel.ownerId,
              priority: panel.priority,
              display: panel.display.name,
              metricIds: panel.metricIds,
              dataSourceId: panel.dataSourceId,
            ),
        ],
        metrics: _metrics,
        results: _results,
      );
      await _snapshotStore.write('dashboard', document.toJson());
    } catch (error) {
      AppLogger.instance.warn('Dashboard', '导出数据大盘快照失败', error: error);
    }
  }

  static String _brief(String text) {
    const maxLength = 120;
    return text.length > maxLength ? '${text.substring(0, maxLength)}…' : text;
  }

  static int normalizeRefreshMinutes(int minutes) {
    for (final option in refreshMinuteOptions) {
      if (minutes <= option) {
        return option;
      }
    }
    return refreshMinuteOptions.last;
  }

  static List<String> normalizeSelection(
    Iterable<String> ids, {
    required Iterable<String> allowed,
    int max = maxDashboardWidgets,
  }) {
    final allowedIds = allowed.toSet();
    final result = <String>[];
    for (final id in ids) {
      if (allowedIds.contains(id) && !result.contains(id)) {
        result.add(id);
        if (result.length >= max) {
          break;
        }
      }
    }
    return result;
  }

  @override
  void dispose() {
    _panelScheduler.cancel();
    unawaited(_stopSources());
    super.dispose();
  }
}
