import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kDebugMode, TargetPlatform;
import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../core/app_feedback.dart';
import '../../../core/app_logger.dart';
import '../../../core/design_tokens.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../../../widgets/pane_viewport.dart';
import '../../../widgets/plugin_ui/plugin_page_host.dart';
import '../../../widgets/plugin_ui/plugin_ui_controller.dart';
import '../../../widgets/plugin_ui/plugin_ui_renderer.dart';
import '../../../widgets/plugin_ui/plugin_ui_tokens.dart';
import '../application/dashboard_service.dart';
import '../domain/dashboard_card_size.dart';
import '../domain/dashboard_metric.dart';
import '../domain/dashboard_panel.dart';

/// 卡片动作调度器的工厂。
///
/// 每块挂载的卡片、每个配置弹窗各拿一个实例：包内 QuickJS 引擎跟着宿主
/// 生命周期释放，不跨页面共享。
typedef DashboardDispatcherFactory = PluginActionDispatcher Function();

/// 一块面板用 `ui.json` 提供的卡片组件与配置界面。
///
/// 卡片与配置都只描述数据与交互，外壳尺寸、栅格与三态仍由数据大盘控制。
/// [dispatcher] / [dispatcherFactory] 是插件自己的动作执行器；宿主的
/// `dashboard.*` 动作由这里补齐。动态面板优先用 [dispatcherFactory]，避免
/// 装配期就创建 QuickJS 引擎。
class DashboardCardUiBinding {
  const DashboardCardUiBinding({
    required this.pluginId,
    this.card,
    this.settings,
    this.dispatcher,
    this.dispatcherFactory,
    this.imageResolver,
    this.tick,
  }) : assert(card != null || settings != null, '卡片与配置界面至少提供一份');

  final String pluginId;

  /// 卡片 ui.json，根组件由 `PluginUiRenderer` 渲染；仅提供配置界面的面板为 null。
  final PluginUiDocument? card;

  /// 可选的配置界面 ui.json，由宿主弹窗承载（对应 Android configure activity）。
  final PluginUiDocument? settings;

  /// 固定执行器（内置 DSL 卡片用）。
  final PluginActionDispatcher? dispatcher;

  /// 按需创建执行器（已安装插件用）；调用方负责释放。
  final DashboardDispatcherFactory? dispatcherFactory;

  /// 包内图片路径解析器。
  final PluginImageResolver? imageResolver;

  /// 可选定时刷新声明；由宿主 tick 调插件动作。
  final PluginDashboardTick? tick;

  PluginActionDispatcher? createDispatcher() =>
      dispatcherFactory?.call() ?? dispatcher;

  bool get hasCountdown {
    final document = card;
    return document != null && _containsCountdown(document.root);
  }

  static bool _containsCountdown(PluginUiNode node) {
    for (final value in node.props.values) {
      if (value is Map && value['format'] == 'countdown') {
        return true;
      }
    }
    for (final child in node.children) {
      if (_containsCountdown(child)) {
        return true;
      }
    }
    return false;
  }
}

/// 卡片基准高度随系统字号缩放（1.0–1.5 倍）。
///
/// 顶部实时面板与千里眼页面卡共用同一套最小高度（[DashboardCardSizeContract.minHeight]）与
/// 缩放，避免放大字号后卡片高度不够、内容被裁掉。
double dashboardCardHeight(BuildContext context, {required double base}) {
  final scale = MediaQuery.textScalerOf(context)
      .scale(1.0)
      .clamp(
        DashboardCardSizeContract.minTextScale,
        DashboardCardSizeContract.maxTextScale,
      )
      .toDouble();
  return base * scale;
}

/// 用 ui.json 组件树渲染一块面板。
///
/// 宿主把快照里的指标注入控制器的 `state.metrics`，把顶部/页面区分注入
/// `env.compact`，并把槽位真实尺寸注入 `env.width` / `env.height` /
/// `env.textScale`、`env.sizeClass` 与宿主保证的最小尺寸 `env.minWidth` /
/// `env.minHeight`；插件不需要知道 `DashboardService` 的存在。
class DashboardCardUiHost extends StatefulWidget {
  const DashboardCardUiHost({
    super.key,
    required this.binding,
    required this.service,
    required this.panel,
    required this.compact,
    this.onOpenSettings,
  });

  final DashboardCardUiBinding binding;
  final DashboardService service;
  final DashboardPanel panel;
  final bool compact;
  final VoidCallback? onOpenSettings;

  @override
  State<DashboardCardUiHost> createState() => _DashboardCardUiHostState();
}

/// 承载可能每次 build 都变化的设置回调。
///
/// 卡片控制器和 QuickJS 执行器只在真正需要时重建，不能把闭包引用当成
/// 重建条件；回调通过稳定 holder 转发，避免父级 rebuild 击穿运行态。
class _SettingsCallbackHolder {
  VoidCallback? callback;
}

class _DashboardCardUiHostState extends State<DashboardCardUiHost>
    with WidgetsBindingObserver {
  late PluginUiController _controller;
  PluginActionDispatcher? _dispatcher;
  bool _ownsDispatcher = false;
  final _settingsCallback = _SettingsCallbackHolder();

  Timer? _actionTimer;
  Timer? _repaintTimer;
  Timer? _retryTimer;
  bool _tickInFlight = false;
  int _tickFailures = 0;
  bool _sizeTickScheduled = false;
  bool _paused = false;
  bool _disposed = false;

  /// 控制器代数；旧 tick 的异步结果不得回写或复位新控制器的在途标记。
  int _generation = 0;

  /// 已到点并补跑过 tick 的倒计时目标；目标更新前不重复触发。
  String? _countdownBoundaryKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settingsCallback.callback = widget.onOpenSettings;
    _controller = _buildController();
    widget.service.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    await _controller.load();
    if (!mounted || _disposed) {
      return;
    }
    _startTicks();
  }

  /// 上一次控制器里由插件动作写入的 state；重建时带过去，避免先渲染空帧。
  Map<String, Object?> _carryOverState = const <String, Object?>{};

  /// 当前主题的表面语义色（明暗、surface、onSurface …）。
  ///
  /// 主题色只能在 `didChangeDependencies` 之后读：`initState` 里调
  /// `Theme.of` 会在 debug 下直接抛「before initState() completed」。
  Map<String, Object?> _themeEnv = const <String, Object?>{};

  String get _currentBrightness => _themeEnv['brightness'] is String
      ? _themeEnv['brightness']! as String
      : 'light';

  /// 传给插件动作的环境参数：真实表面色让插件不必再猜底色。
  Map<String, Object?> get _actionEnv => <String, Object?>{
    'brightness': _currentBrightness,
    'compact': widget.compact,
    'layoutClass': _controller.env['layoutClass'],
    'pane': _controller.env['pane'],
    'width': _controller.env['width'],
    'height': _controller.env['height'],
    'textScale': _controller.env['textScale'],
    'sizeClass': _controller.env['sizeClass'],
    'minWidth': _controller.env['minWidth'],
    'minHeight': _controller.env['minHeight'],
    'surface': _themeEnv['surface'],
    'surfaceContainerLow': _themeEnv['surfaceContainerLow'],
    'surfaceContainer': _themeEnv['surfaceContainer'],
    'onSurface': _themeEnv['onSurface'],
    'onSurfaceVariant': _themeEnv['onSurfaceVariant'],
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = pluginThemeEnv(context);
    final changed = next['brightness'] != _themeEnv['brightness'];
    _themeEnv = next;
    _controller.updateEnv(next);
    if (!changed) {
      return;
    }
    // 明暗切换：立刻按新主题重算一次配色，不等下一个 tick 周期。
    final tick = widget.binding.tick;
    if (tick != null) {
      unawaited(_runTick(tick));
    }
  }

  PluginUiController _buildController() {
    _disposeDispatcher();
    final dispatcher = widget.binding.createDispatcher();
    _dispatcher = dispatcher;
    _ownsDispatcher =
        widget.binding.dispatcherFactory != null && dispatcher != null;
    return PluginUiController(
      pluginId: widget.binding.pluginId,
      document: widget.binding.card!,
      dispatcher: DashboardCardDispatcher(
        service: widget.service,
        delegate: dispatcher,
        onOpenSettings: () => _settingsCallback.callback?.call(),
      ),
      env: <String, Object?>{
        'compact': widget.compact,
        'minWidth': DashboardCardSizeContract.minWidth,
        // 首帧 LayoutBuilder 会用当前字号缩放后的实际保证值覆盖。
        'minHeight': DashboardCardSizeContract.minHeight,
        ..._themeEnv,
      },
      initialState: _state(carryOver: _carryOverState),
      onToast: (message) => showGlobalAppMessage(message),
    );
  }

  Map<String, Object?> _state({
    Map<String, Object?> carryOver = const <String, Object?>{},
  }) {
    final sourceId = widget.panel.dataSourceId;
    final result = sourceId == null
        ? null
        : widget.service.snapshot.results[sourceId];
    final metrics = widget.service.metricsForPanel(widget.panel);
    return <String, Object?>{
      ...carryOver,
      'panel': <String, Object?>{
        'id': widget.panel.id,
        'title': widget.panel.title,
        'description': widget.panel.description,
      },
      'metrics': _metricTree(metrics),
      'metric': metrics.isEmpty ? null : _metricPayload(metrics.values.first),
      'result': <String, Object?>{
        'ok': result?.ok ?? false,
        'message': result?.message ?? '',
      },
    };
  }

  /// 指标 id 含点号，按 `.` 拆成嵌套 map，才能被 DSL 的路径解析器逐段读取。
  static Map<String, Object?> _metricTree(
    Map<String, DashboardMetric> metrics,
  ) {
    final root = <String, Object?>{};
    for (final entry in metrics.entries) {
      final segments = entry.key.split('.');
      var node = root;
      for (final segment in segments.take(segments.length - 1)) {
        final child = node[segment];
        if (child is Map<String, Object?>) {
          node = child;
        } else {
          final created = <String, Object?>{};
          node[segment] = created;
          node = created;
        }
      }
      node[segments.last] = _metricPayload(entry.value);
    }
    return root;
  }

  /// 单块指标的通用字段；`state.metric` 取面板的第一个可用指标，供
  /// 单指标卡片用同一份 `ui.json` 复用在多个面板上。
  static Map<String, Object?> _metricPayload(DashboardMetric metric) {
    final expiresAt = metric.expiresAt;
    return <String, Object?>{
      'id': metric.id,
      'label': metric.label,
      'value': metric.value,
      'text': metric.text,
      'unit': metric.unit,
      'ratio': metric.ratio,
      'status': metric.status.name,
      // 到期时间同时给两种形态：毫秒时间戳可配 `format: countdown/datetime`，
      // 短文案直接绑定，卡片不用自己算时区与格式。
      'expiresAt': expiresAt?.millisecondsSinceEpoch,
      'expiresAtLabel': expiresAt == null
          ? ''
          : formatDashboardExpiry(expiresAt),
      'updatedAt': metric.updatedAt.toIso8601String(),
    };
  }

  void _onServiceChanged() {
    if (!mounted) {
      return;
    }
    // 只覆盖宿主负责的几块数据，保留 onLoad / 动作写回的 state 字段。
    final state = _state();
    _controller.state['panel'] = state['panel'];
    _controller.state['metrics'] = state['metrics'];
    _controller.state['metric'] = state['metric'];
    _controller.state['result'] = state['result'];
    _controller.notifyStateChanged();
    // 插件配置保存后宿主会通知一次；顺手补跑 tick，配色立即生效。
    final tick = widget.binding.tick;
    if (tick != null) {
      unawaited(_runTick(tick));
    }
  }

  /// 启动宿主 tick：动作按 `intervalSeconds` 调插件，倒计时每秒本地重绘。
  ///
  /// 倒计时不需要每秒进 QuickJS：插件动作返回切换时间戳，DSL 用
  /// `format: countdown` 在 Dart 侧算文本。
  void _startTicks() {
    final tick = widget.binding.tick;
    if (tick == null || widget.binding.card == null) {
      return;
    }
    _actionTimer?.cancel();
    _repaintTimer?.cancel();
    _retryTimer?.cancel();
    _countdownBoundaryKey = null;
    _actionTimer = Timer.periodic(
      Duration(seconds: tick.intervalSeconds),
      (_) => unawaited(_runTick(tick)),
    );
    if (widget.binding.hasCountdown) {
      _repaintTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_paused || _disposed) {
          return;
        }
        _controller.notifyStateChanged();
        _kickDueCountdown();
      });
    }
    // 卡片初值只来自插件动作（card.json 通常没有 onLoad），周期定时器要到
    // 第一个 interval 才触发；挂载时先跑一次，避免新卡片空文本一个周期。
    unawaited(_runTick(tick));
  }

  Future<void> _runTick(PluginDashboardTick tick) async {
    if (_paused || _disposed || _tickInFlight) {
      return;
    }
    final generation = _generation;
    _tickInFlight = true;
    try {
      final result = await _controller.runSilently(tick.action, _actionEnv);
      if (_disposed || generation != _generation) {
        return;
      }
      if (result.ok) {
        _tickFailures = 0;
        // 之前因连续失败退避时可能已经停掉周期定时器；恢复成功后重新挂上，
        // 不能等用户重开页面才恢复自动刷新。
        if (_actionTimer == null) {
          _startTicks();
        }
        return;
      }
      _tickFailures++;
      AppLogger.instance.warn(
        'Dashboard',
        '面板 ${widget.panel.id} 的定时动作 ${tick.action} 失败'
            '（连续 $_tickFailures 次）：${result.message ?? result.code ?? ''}',
      );
      if (_tickFailures >= 3) {
        // 连续失败不永久停表：按 2×/4×… 退避重试（上限 5 分钟），
        // 网络或服务恢复后自动回到正常周期。
        _actionTimer?.cancel();
        _actionTimer = null;
        _scheduleRetry(tick);
      }
    } finally {
      if (generation == _generation) {
        _tickInFlight = false;
      }
    }
  }

  /// 连续失败后的退避重试：间隔从 2 倍周期开始翻倍，最长 5 分钟。
  ///
  /// 到点后重新走 [_startTicks]，成功一次即清零失败计数并恢复正常周期。
  void _scheduleRetry(PluginDashboardTick tick) {
    _retryTimer?.cancel();
    var seconds = tick.intervalSeconds * 2;
    for (var i = 3; i < _tickFailures && seconds < 300; i++) {
      seconds *= 2;
    }
    seconds = seconds.clamp(1, 300);
    _retryTimer = Timer(Duration(seconds: seconds), () {
      if (_disposed) {
        return;
      }
      _startTicks();
    });
  }

  /// 倒计时到点后立即补跑一次 tick，不把时段/状态切换拖到下一个周期。
  ///
  /// 倒计时文本由 Dart 每秒本地重算；但 `state.headline` 等字段仍来自插件
  /// 动作结果，只在周期性 tick 时才更新。目标时刻一过就补跑，同一个已到点
  /// 目标只触发一次，避免动作失败时每秒重试；目标刷新后自动重置。
  void _kickDueCountdown() {
    final tick = widget.binding.tick;
    if (tick == null || _tickInFlight) {
      return;
    }
    final due = _dueCountdownTargets(DateTime.now().millisecondsSinceEpoch);
    if (due.isEmpty) {
      _countdownBoundaryKey = null;
      return;
    }
    due.sort();
    final key = due.join(',');
    if (key == _countdownBoundaryKey) {
      return;
    }
    _countdownBoundaryKey = key;
    unawaited(_runTick(tick));
  }

  /// 卡片里 `format: countdown` 绑定已到点的目标时刻（毫秒时间戳）。
  List<int> _dueCountdownTargets(int nowMs) {
    final document = widget.binding.card;
    if (document == null) {
      return const <int>[];
    }
    final due = <int>[];
    void visit(PluginUiNode node) {
      for (final value in node.props.values) {
        if (value is! Map || value['format'] != 'countdown') {
          continue;
        }
        final target = _controller.resolveBoundValue(value);
        if (target is num && nowMs >= target.toInt()) {
          due.add(target.toInt());
        }
      }
      for (final child in node.children) {
        visit(child);
      }
    }

    visit(document.root);
    return due;
  }

  /// 桌面端窗口失焦（inactive）时卡片仍可见，不能按移动端后台处理。
  static bool get _desktopShell =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.linux;

  static bool _lifecyclePauses(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      return !_desktopShell;
    }
    return state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final paused = _lifecyclePauses(state);
    if (_paused == paused) {
      return;
    }
    _paused = paused;
    if (!paused) {
      final tick = widget.binding.tick;
      if (tick != null) {
        unawaited(_runTick(tick));
      }
    }
  }

  @override
  void didUpdateWidget(covariant DashboardCardUiHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 父级每次 rebuild 都会新建 onOpenSettings 闭包；只更新 holder，
    // 不把运行中的控制器与 QuickJS 引擎一起销毁。
    _settingsCallback.callback = widget.onOpenSettings;
    if (oldWidget.binding == widget.binding &&
        oldWidget.panel.id == widget.panel.id &&
        oldWidget.compact == widget.compact &&
        oldWidget.service == widget.service) {
      return;
    }
    oldWidget.service.removeListener(_onServiceChanged);
    _actionTimer?.cancel();
    _repaintTimer?.cancel();
    _retryTimer?.cancel();
    _actionTimer = null;
    _repaintTimer = null;
    _retryTimer = null;
    _countdownBoundaryKey = null;
    _carryOverState = Map<String, Object?>.from(_controller.state);
    _controller.dispose();
    _generation++;
    _tickInFlight = false;
    _tickFailures = 0;
    _controller = _buildController();
    widget.service.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  void _disposeDispatcher() {
    final dispatcher = _dispatcher;
    _dispatcher = null;
    if (_ownsDispatcher && dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
    _ownsDispatcher = false;
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _actionTimer?.cancel();
    _repaintTimer?.cancel();
    _retryTimer?.cancel();
    widget.service.removeListener(_onServiceChanged);
    _controller.dispose();
    _disposeDispatcher();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 每张卡片独立成层：单张卡片的绘制/重排失败或高频重绘不会波及同屏其他卡片。
    // 槽位尺寸随窗口变化：在 LayoutBuilder 里把真实宽高与字号缩放写进 env，
    // 插件可用 `env.width` / `env.height` / `env.textScale` 做进一步适配。
    return RepaintBoundary(
      key: ValueKey<String>('plugin-card-boundary-${widget.panel.id}'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 0.0;
          final height = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 0.0;
          final textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final paneMetrics = PaneViewport.maybeOf(context);
          final changed = _controller.updateEnvSilently(<String, Object?>{
            'width': width,
            'height': height,
            'textScale': textScale,
            'layoutClass':
                (paneMetrics?.layoutClass ?? resolvePaneLayoutClass(width))
                    .name,
            'sizeClass': DashboardCardSizeContract.resolveSizeClass(
              width,
              height,
            ).wire,
            'pane': (paneMetrics?.paneRole ?? PaneRole.single).wire,
            'minWidth': DashboardCardSizeContract.minWidth,
            'minHeight': DashboardCardSizeContract.effectiveMinHeight(
              textScale,
            ),
          });
          if (changed) {
            _scheduleSizeTick();
          }
          return _buildCard(context);
        },
      ),
    );
  }

  /// 槽位尺寸/字号变化后补跑一次 tick，让插件按新的 env 重算文案。
  void _scheduleSizeTick() {
    final tick = widget.binding.tick;
    if (tick == null || _paused || _disposed || _sizeTickScheduled) {
      return;
    }
    _sizeTickScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _sizeTickScheduled = false;
      if (_disposed || _paused) {
        return;
      }
      unawaited(_runTick(tick));
    });
  }

  /// 内容超出槽位高度时允许纵向滚动兜底，不再把底部文字直接裁掉；
  /// 内容不足时用 minHeight 撑满，保持原有的垂直居中与背景铺满。
  ///
  /// 滚动兜底不再是“静默”的：溢出时显示滚动条，Debug 下额外显示角标并记日志。
  Widget _scrollableContent(Widget child) {
    return _CardScrollContent(panelId: widget.panel.id, child: child);
  }

  Widget _buildCard(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final document = widget.binding.card!;
        // 根节点声明的背景色铺满整块面板（含宿主内边距），让插件能按时段、
        // 状态整卡换色，而不只是给内部一块上色。
        final background = pluginHexColor(
          _controller.resolveBoundValue(document.root.props['background']),
        );
        Widget content = Padding(
          padding: const EdgeInsets.fromLTRB(
            DashboardCardSizeContract.horizontalPadding,
            DashboardCardSizeContract.verticalPadding,
            DashboardCardSizeContract.horizontalPadding,
            DashboardCardSizeContract.verticalPadding,
          ),
          child: PluginUiRenderer(
            pluginId: widget.binding.pluginId,
            controller: _controller,
            node: document.root,
            imageResolver: widget.binding.imageResolver,
            applyRootBackground: false,
          ),
        );
        final error = _controller.error;
        final hasError = error != null && error.trim().isNotEmpty;
        if (hasError) {
          final errorColor = Theme.of(context).colorScheme.error;
          if (widget.compact) {
            // 紧凑槽位只有约 92px，追加整行错误会把卡片顶出可视区并被裁掉。
            // 改成右上角小徽标 + Tooltip，既不占布局又能看到失败原因。
            content = Stack(
              children: [
                content,
                Positioned(
                  top: 2,
                  right: 2,
                  child: Tooltip(
                    message: error,
                    waitDuration: const Duration(milliseconds: 200),
                    child: Icon(
                      Icons.error_outline_rounded,
                      size: 14,
                      color: errorColor,
                    ),
                  ),
                ),
              ],
            );
          } else {
            content = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                content,
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: errorColor,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          error,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: errorColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          }
        }
        if (background == null) {
          // 卡片内容超出槽位时不再直接裁掉：滚动兜底，避免底部文字被遮挡。
          return Tooltip(
            message: _tooltipMessage(document),
            waitDuration: const Duration(milliseconds: 350),
            child: ClipRect(child: _scrollableContent(content)),
          );
        }
        if (background.a < 1) {
          // 半透明底色叠在宿主卡片表面上时，用一层同色渐变做出轻微的光泽，
          // 避免大片纯色平涂显得又薄又假；不透明底色仍走原来的平涂。
          final strongAlpha = background.a * 1.35 > 1
              ? 1.0
              : background.a * 1.35;
          final weakAlpha = background.a * 0.7;
          return Tooltip(
            message: _tooltipMessage(document),
            waitDuration: const Duration(milliseconds: 350),
            child: ClipRect(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: <Color>[
                      background.withValues(alpha: strongAlpha),
                      background.withValues(alpha: weakAlpha),
                    ],
                  ),
                ),
                child: _scrollableContent(content),
              ),
            ),
          );
        }
        return Tooltip(
          message: _tooltipMessage(document),
          waitDuration: const Duration(milliseconds: 350),
          child: ClipRect(
            child: ColoredBox(
              color: background,
              child: _scrollableContent(content),
            ),
          ),
        );
      },
    );
  }

  /// 卡片悬停提示：优先用卡片根节点声明的 `tooltip`（可绑定动态 state，
  /// 例如当前时段与切换时间），没声明时回落到面板标题 + 描述。
  String _tooltipMessage(PluginUiDocument document) {
    final resolved =
        _controller
            .resolveNodeValue(document.root.props['tooltip'])
            ?.toString()
            .trim() ??
        '';
    if (resolved.isNotEmpty) {
      return resolved;
    }
    final description = widget.panel.description.trim();
    return description.isEmpty
        ? widget.panel.title
        : '${widget.panel.title}\n$description';
  }
}

/// 宿主补进插件动作的 `dashboard.*` 部分；其余委托给插件自己的执行器。
class DashboardCardDispatcher
    implements DisposablePluginActionDispatcher, PluginActionTimeoutProvider {
  const DashboardCardDispatcher({
    required this.service,
    required this.delegate,
    required this.onOpenSettings,
  });

  final DashboardService service;
  final PluginActionDispatcher? delegate;
  final VoidCallback? onOpenSettings;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    switch (action) {
      case 'dashboard.refresh':
        await service.refreshNow();
        return const PluginActionResult();
      // 旧文档曾使用 camelCase 的非法动作 id，保留兼容别名但不再推荐。
      case 'dashboard.open_settings' || 'dashboard.openSettings':
        onOpenSettings?.call();
        return const PluginActionResult();
      default:
        final dispatcher = delegate;
        if (dispatcher == null) {
          return PluginActionResult.failure(
            '未注册动作「$action」',
            code: 'action_unknown',
          );
        }
        return dispatcher.dispatch(action, params, reporter: reporter);
    }
  }

  @override
  Duration? timeoutFor(String action) {
    final dispatcher = delegate;
    if (dispatcher is PluginActionTimeoutProvider) {
      return (dispatcher as PluginActionTimeoutProvider).timeoutFor(action);
    }
    return null;
  }

  @override
  void dispose() {
    final dispatcher = delegate;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
  }
}

/// 在宿主弹窗里打开一块面板的配置界面。
///
/// 表单、onLoad、保存动作与关闭都复用 `PluginPageHost` 的既有语义。
Future<void> showDashboardCardSettingsDialog(
  BuildContext context, {
  required DashboardCardUiBinding binding,
  required DashboardService service,
  required DashboardPanel panel,
}) {
  final document = binding.settings;
  if (document == null) {
    return Future.value();
  }
  return showDialog<void>(
    context: context,
    builder: (_) => _DashboardCardSettingsDialog(
      document: document,
      binding: binding,
      service: service,
      panel: panel,
    ),
  );
}

/// 设置弹窗自己持有插件执行器：每打开一次建一个 QuickJS 引擎，关闭即释放。
class _DashboardCardSettingsDialog extends StatefulWidget {
  const _DashboardCardSettingsDialog({
    required this.document,
    required this.binding,
    required this.service,
    required this.panel,
  });

  final PluginUiDocument document;
  final DashboardCardUiBinding binding;
  final DashboardService service;
  final DashboardPanel panel;

  @override
  State<_DashboardCardSettingsDialog> createState() =>
      _DashboardCardSettingsDialogState();
}

class _DashboardCardSettingsDialogState
    extends State<_DashboardCardSettingsDialog> {
  late final PluginActionDispatcher _dispatcher;

  @override
  void initState() {
    super.initState();
    _dispatcher = DashboardCardDispatcher(
      service: widget.service,
      delegate: widget.binding.createDispatcher(),
      onOpenSettings: null,
    );
  }

  @override
  void dispose() {
    final dispatcher = _dispatcher;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: SizedBox(
        width: 520,
        child: PluginPageHost(
          pluginId: widget.binding.pluginId,
          document: widget.document,
          dispatcher: _dispatcher,
          env: <String, Object?>{'compact': false, ...pluginThemeEnv(context)},
          useBackArrow: false,
          initialState: <String, Object?>{
            'panel': <String, Object?>{
              'id': widget.panel.id,
              'title': widget.panel.title,
            },
          },
          imageResolver: widget.binding.imageResolver,
          onClose: () => Navigator.of(context).pop(),
        ),
      ),
    );
  }
}

/// 卡片纵向滚动兜底：溢出时显示滚动条，Debug 下显示溢出角标并记录日志。
///
/// 之前溢出时关闭了滚动条并直接 ClipRect，用户看不到“还能滚动”，
/// 底部内容视觉上就像被遮挡。这里让溢出状态可发现、可诊断。
class _CardScrollContent extends StatefulWidget {
  const _CardScrollContent({required this.panelId, required this.child});

  final String panelId;
  final Widget child;

  @override
  State<_CardScrollContent> createState() => _CardScrollContentState();
}

class _CardScrollContentState extends State<_CardScrollContent> {
  final ScrollController _controller = ScrollController();
  bool _overflowing = false;
  bool _logged = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _syncOverflow(double maxScrollExtent) {
    final next = maxScrollExtent > 0.01;
    if (next == _overflowing) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || next == _overflowing) {
        return;
      }
      setState(() {
        _overflowing = next;
        if (!next) {
          _logged = false;
        }
      });
      if (next && !_logged) {
        _logged = true;
        if (kDebugMode) {
          AppLogger.instance.warn(
            'Dashboard',
            '面板 ${widget.panelId} 内容超出槽位高度，已启用纵向滚动兜底',
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) {
          return widget.child;
        }
        // 首帧布局后补查一次，避免仅依赖滚动通知而漏掉初始溢出。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _controller.hasClients) {
            _syncOverflow(_controller.position.maxScrollExtent);
          }
        });
        return NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            _syncOverflow(notification.metrics.maxScrollExtent);
            return false;
          },
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: Scrollbar(
                  controller: _controller,
                  interactive: true,
                  thumbVisibility: _overflowing,
                  child: SingleChildScrollView(
                    controller: _controller,
                    primary: false,
                    physics: const ClampingScrollPhysics(),
                    child: _CardViewportBox(
                      viewportWidth: constraints.maxWidth,
                      viewportHeight: constraints.maxHeight,
                      child: widget.child,
                    ),
                  ),
                ),
              ),
              if (kDebugMode && _overflowing)
                Positioned(
                  right: 2,
                  bottom: 2,
                  child: Tooltip(
                    message: '卡片内容超出槽位高度，可滚动查看',
                    child: Icon(
                      Icons.unfold_more_rounded,
                      size: 14,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 给滚动容器里的卡片内容一个「先按自然高度测量、再按
/// max(槽位高度, 自然高度) 定高布局」的约束。
///
/// `SingleChildScrollView` 会让子树拿到无界 maxHeight，渲染器的 column
/// 因此判定高度无界并关闭纵向 flex，`flex: 1 + justify: center` 的正文
/// 就无法在槽位里垂直居中。这里做两遍布局：第一遍量出内容自然高度
/// （此时纵向 flex 关闭）；第二遍给出确定高度，内容未溢出时等于槽位高度
/// （flex 生效、垂直居中），溢出时等于自然高度（由外层滚动兜底）。
class _CardViewportBox extends SingleChildRenderObjectWidget {
  const _CardViewportBox({
    required this.viewportWidth,
    required this.viewportHeight,
    super.child,
  });

  final double viewportWidth;
  final double viewportHeight;

  @override
  _RenderCardViewportBox createRenderObject(BuildContext context) {
    return _RenderCardViewportBox(
      viewportWidth: viewportWidth,
      viewportHeight: viewportHeight,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCardViewportBox renderObject,
  ) {
    renderObject
      ..viewportWidth = viewportWidth
      ..viewportHeight = viewportHeight;
  }
}

/// 继承 [RenderProxyBox] 以复用其已验证的绘制与命中测试实现；
/// 手写 RenderBox 时漏掉 paint / hitTestChildren 会让整张卡片静默空白。
class _RenderCardViewportBox extends RenderProxyBox {
  _RenderCardViewportBox({
    required double viewportWidth,
    required double viewportHeight,
  }) : // ignore: prefer_initializing_formals
       // ignore: prefer_initializing_formals
       _viewportWidth = viewportWidth,
       // ignore: prefer_initializing_formals
       _viewportHeight = viewportHeight;

  double _viewportWidth;
  double _viewportHeight;

  set viewportWidth(double value) {
    if (value == _viewportWidth) {
      return;
    }
    _viewportWidth = value;
    markNeedsLayout();
  }

  set viewportHeight(double value) {
    if (value == _viewportHeight) {
      return;
    }
    _viewportHeight = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    final width = _viewportWidth;
    if (child == null) {
      size = constraints.constrain(Size(width, _viewportHeight));
      return;
    }
    // 第一遍：无界高度下量出内容自然高度（渲染器会按无界模式关闭纵向 flex）。
    child.layout(
      BoxConstraints(
        minWidth: width,
        maxWidth: width,
        minHeight: 0,
        maxHeight: double.infinity,
      ),
      parentUsesSize: true,
    );
    final naturalHeight = child.size.height;
    final targetHeight = naturalHeight > _viewportHeight
        ? naturalHeight
        : _viewportHeight;
    // 第二遍：给出确定高度，让 flex 子节点在未溢出时撑满槽位并垂直居中。
    child.layout(
      BoxConstraints.tightFor(width: width, height: targetHeight),
      parentUsesSize: true,
    );
    size = constraints.constrain(Size(width, targetHeight));
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    return constraints.constrain(Size(_viewportWidth, _viewportHeight));
  }
}
