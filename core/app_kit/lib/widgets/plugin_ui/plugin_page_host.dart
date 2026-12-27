import 'dart:async';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/material.dart';

import '../../core/app_feedback.dart';
import '../../core/design_tokens.dart';
import '../../services/plugins/plugin_action.dart';
import '../../services/plugins/plugin_event_bus.dart';
import '../pane_viewport.dart';
import 'plugin_ui_controller.dart';
import 'plugin_ui_renderer.dart';

/// 插件页宿主：负责 `onLoad`、busy/error 状态、标题与关闭。
///
/// 渲染细节全在 [PluginUiRenderer]；这里不认任何具体组件。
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
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    switch (state) {
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _dispatchLifecycle(widget.document.lifecycle.hide);
      case AppLifecycleState.resumed:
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
    final reload = widget.onReload;
    if (reload != null) {
      await reload(_controller);
      return;
    }
    await _controller.load();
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
    WidgetsBinding.instance.removeObserver(this);
    _dispatchLifecycle(widget.document.lifecycle.dispose);
    _controller.removeListener(_handleChanged);
    for (final subscription in _eventSubscriptions) {
      subscription.cancel();
    }
    _eventSubscriptions.clear();
    _controller.dispose();
    final dispatcher = widget.dispatcher;
    if (dispatcher is DisposablePluginActionDispatcher) {
      dispatcher.dispose();
    }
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
        final layoutClass = resolvePaneLayoutClass(
          width,
          previous: _layoutClass,
        );
        _layoutClass = layoutClass;
        _controller.updateEnvSilently(
          PaneMetrics(
            width: width,
            height: height,
            layoutClass: layoutClass,
          ).toPluginEnv(),
        );
        return _buildHostBody(context);
      },
    );
  }

  Widget _buildHostBody(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final title =
            _controller.document.title ?? widget.document.title ?? '插件';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.xxl,
                AppSpacing.page,
                0,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: AppTextSizes.headline,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  if (widget.onClose != null)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
              ),
            ),
            if (_controller.busy)
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.sm),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (_controller.error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.page,
                  AppSpacing.sm,
                  AppSpacing.page,
                  0,
                ),
                child: Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          _controller.error!,
                          style: TextStyle(
                            fontSize: AppTextSizes.small,
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _controller.busy
                            ? null
                            : () => unawaited(_reload()),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                key: PageStorageKey<String>('plugin-scroll-${widget.pluginId}'),
                padding: AppSpacing.pagePadding,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: KeyedSubtree(
                    key: ValueKey<Object>(_controller.document.root),
                    child: PluginUiRenderer(
                      pluginId: widget.pluginId,
                      controller: _controller,
                      node: _controller.document.root,
                      imageResolver: widget.imageResolver,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
