import 'dart:async';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';

import '../../core/app_feedback.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../pane_viewport.dart';
import 'plugin_page_shell.dart';
import 'plugin_page_size.dart';
import 'plugin_ui_controller.dart';
import 'plugin_ui_renderer.dart';

/// 插件页宿主：负责 `onLoad`、busy/error 状态、最小视窗与外层交互。
///
/// 渲染细节全在 [PluginUiRenderer]；头部动作固定由宿主经 [PluginPageShell]
/// 提供（返回/关闭 + 重新加载），插件不在头部声明按钮。
/// 宿主保证插件页至少按 360×480 的逻辑视窗排版，并把 `env.minWidth` /
/// `env.minHeight` / `env.viewportClass` 注入环境。
class PluginPageHost extends StatefulWidget {
  const PluginPageHost({
    super.key,
    required this.pluginId,
    required this.document,
    required this.dispatcher,
    this.env = const <String, Object?>{},
    this.initialState = const <String, Object?>{},
    this.initialForm = const <String, Object?>{},
    this.onClose,
    this.onBack,
    this.useBackArrow = true,
    this.subtitle,
    this.imageResolver,
    this.events,
    this.autoLoad = true,
    this.onControllerReady,
    this.onReload,
  });

  final String pluginId;
  final PluginUiDocument document;
  final PluginActionDispatcher dispatcher;
  final Map<String, Object?> env;
  final Map<String, Object?> initialState;
  final Map<String, Object?> initialForm;
  final VoidCallback? onClose;

  /// 返回动作；为空时回落到 [onClose]。脚本页用它先弹页面栈再退出。
  final VoidCallback? onBack;

  /// true：头部显示返回箭头（插件主页面，退出回插件列表）；
  /// false：显示关闭 `×`（对话框/弹层宿主）。
  final bool useBackArrow;

  /// 可选副标题（例如插件版本或来源说明）。
  final String? subtitle;

  final PluginImageResolver? imageResolver;

  /// 宿主事件总线；默认用应用内单例，测试可注入独立实例。
  final PluginEventBus? events;

  /// 静态 `ui.json` 页面在挂载时自动执行 `onLoad`；脚本 UI 传 false。
  final bool autoLoad;

  /// 控制器创建后的初始化钩子；脚本 UI 用它加载源码并首次渲染。
  final FutureOr<void> Function(PluginUiController controller)?
  onControllerReady;

  /// 错误条「重试」按钮；为空时重跑静态 `onLoad`。
  final FutureOr<void> Function(PluginUiController controller)? onReload;

  @override
  State<PluginPageHost> createState() => _PluginPageHostState();
}

class _PluginPageHostState extends State<PluginPageHost>
    with WidgetsBindingObserver {
  late final PluginUiController _controller;
  final List<PluginEventSubscription> _eventSubscriptions =
      <PluginEventSubscription>[];
  bool _closeHandled = false;
  PaneLayoutClass? _layoutClass;
  Timer? _refreshTimer;
  bool _pageActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = PluginUiController(
      pluginId: widget.pluginId,
      document: widget.document,
      dispatcher: widget.dispatcher,
      env: widget.env,
      initialState: widget.initialState,
      initialForm: widget.initialForm,
      onToast: (message) {
        showGlobalAppMessage(message);
      },
    );
    _controller.addListener(_handleChanged);
    _controller.onReloadRequested = _reload;
    _attachEventSubscriptions();
    final ready = widget.onControllerReady;
    if (ready != null) {
      unawaited(Future<void>.sync(() => ready(_controller)));
    } else if (widget.autoLoad) {
      unawaited(_controller.load());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _dispatchLifecycle(widget.document.lifecycle.show);
      }
    });
    _startRefreshTimer();
  }

  void _startRefreshTimer() {
    _stopRefreshTimer();
    if (!mounted || !_pageActive) {
      return;
    }
    final refresh = _controller.document.refresh;
    if (refresh == null || refresh.intervalSeconds <= 0) {
      return;
    }
    _refreshTimer = Timer.periodic(
      Duration(seconds: refresh.intervalSeconds),
      (_) => _tickRefresh(),
    );
  }

  void _stopRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  void _tickRefresh() {
    final refresh = _controller.document.refresh;
    if (refresh == null) {
      _stopRefreshTimer();
      return;
    }
    final resolved = _controller.resolveValue(refresh.action.params);
    final params = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    unawaited(_controller.runSilently(refresh.action.action, params));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _pageActive = false;
        _stopRefreshTimer();
        _dispatchLifecycle(widget.document.lifecycle.hide);
      case AppLifecycleState.resumed:
        _pageActive = true;
        _startRefreshTimer();
        _dispatchLifecycle(widget.document.lifecycle.show);
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// 生命周期动作尽力而为：失败只写日志，不阻塞页面关闭。
  void _dispatchLifecycle(PluginUiActionRef? ref) {
    if (ref == null) {
      return;
    }
    final resolved = _controller.resolveValue(ref.params);
    final params = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    unawaited(
      widget.dispatcher.dispatch(ref.action, params).catchError((Object error) {
        debugPrint('插件生命周期动作 ${ref.action} 失败：$error');
        return const PluginActionResult.failure(
          '生命周期动作失败',
          code: 'lifecycle_failed',
        );
      }),
    );
  }

  Future<void> _reload() async {
    _stopRefreshTimer();
    try {
      final reload = widget.onReload;
      if (reload != null) {
        await reload(_controller);
        return;
      }
      await _controller.load();
    } finally {
      if (mounted) {
        _startRefreshTimer();
      }
    }
  }

  /// 按 `ui.json` 的声明订阅事件源：之后由宿主主动把事件推给页面。
  void _attachEventSubscriptions() {
    final bus = widget.events ?? PluginEventBus.instance;
    for (final subscription in widget.document.subscriptions) {
      final handle = bus.subscribe(
        pluginId: widget.pluginId,
        sourceId: subscription.source,
        channel: subscription.channel,
      );
      if (handle == null) {
        _controller.reportSubscriptionError(
          '事件源「${subscription.source}」不存在，订阅 ${subscription.id} 未生效',
        );
        continue;
      }
      _eventSubscriptions.add(handle);
      handle.events.listen((event) {
        unawaited(
          _controller.applyEvent(
            event,
            subscriptionId: subscription.id,
            onEvent: subscription.onEvent,
          ),
        );
      });
    }
  }

  void _handleChanged() {
    if (_controller.closeRequested && !_closeHandled) {
      _closeHandled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          widget.onClose?.call();
        }
      });
    }
  }

  @override
  void dispose() {
    _pageActive = false;
    _stopRefreshTimer();
    WidgetsBinding.instance.removeObserver(this);
    _dispatchLifecycle(widget.document.lifecycle.dispose);
    _controller.removeListener(_handleChanged);
    for (final subscription in _eventSubscriptions) {
      subscription.cancel();
    }
    _eventSubscriptions.clear();
    _controller.dispose();
    // dispatcher 由创建它的宿主（插件页、卡片设置弹窗等）负责释放；
    // 页面只借用，不能在这里 dispose，否则宿主复用页面状态时会拿到已关闭的通道。
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.sizeOf(context);
        final width = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : media.width;
        final height = constraints.hasBoundedHeight
            ? constraints.maxHeight
            : media.height;
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        final viewport = resolvePluginPageViewport(
          width: width,
          height: height,
          textScale: textScale,
          previous: _layoutClass,
          paneRole: PaneViewport.maybeOf(context)?.paneRole ?? PaneRole.single,
        );
        _layoutClass = viewport.layoutClass;
        _controller.updateEnvSilently(viewport.toPluginEnv());
        final body = _buildHostBody(context);
        if (!viewport.needsHorizontalScroll) {
          return body;
        }
        // 窗口比最小视窗还窄时横向滚动兜底，不再把内容压到 360 以下。
        final actualHeight = viewport.actualHeight > 0
            ? viewport.actualHeight
            : media.height;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: PluginPageSizeContract.minWidth,
            height: actualHeight,
            child: body,
          ),
        );
      },
    );
  }

  Widget _buildHostBody(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final title =
            _controller.document.title ?? widget.document.title ?? '插件';
        final dismiss = widget.onBack ?? widget.onClose;
        // 已有 onLoad/onReload 的页面显示重新加载；纯占位宿主（例如 golden
        // 里的静态渲染）不显示，避免无意义按钮。
        final reload = widget.onReload != null || widget.autoLoad
            ? () => unawaited(_reload())
            : null;
        return PluginPageShell(
          title: title,
          subtitle: widget.subtitle,
          onBack: dismiss,
          dismissIsClose: !widget.useBackArrow,
          onReload: reload,
          busy: _controller.busy,
          error: _controller.error,
          onRetry: () => unawaited(_reload()),
          scrollKey: PageStorageKey<String>('plugin-scroll-${widget.pluginId}'),
          child: PluginUiRenderer(
            pluginId: widget.pluginId,
            controller: _controller,
            node: _controller.document.root,
            imageResolver: widget.imageResolver,
          ),
        );
      },
    );
  }
}
