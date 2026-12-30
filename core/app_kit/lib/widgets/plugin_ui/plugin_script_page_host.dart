import 'dart:async';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:lgroup_plugin_ui_runtime/lgroup_plugin_ui_runtime.dart';
import 'package:flutter/widgets.dart';

import '../../core/app_logger.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

import '../pane_viewport.dart';
import 'plugin_page_host.dart';
import 'plugin_page_size.dart';
import 'plugin_ui_controller.dart';
import 'plugin_ui_renderer.dart';

/// 脚本 UI 页面的会话：加载 `pluginUi.onLoad`、渲染组件树、动作后重渲染。
final class PluginScriptUiSession {
  PluginScriptUiSession({
    required this.pluginId,
    required this.engine,
    required this.env,
    required this.fallbackTitle,
    this.events,
    Map<String, Object?> initialParams = const <String, Object?>{},
  }) : _params = initialParams.isEmpty
           ? const <String, Object?>{}
           : Map<String, Object?>.unmodifiable(initialParams);

  final String pluginId;
  final PluginUiScriptEngine engine;
  final Map<String, Object?> env;
  final String fallbackTitle;
  final PluginEventBus? events;

  PluginUiController? _controller;

  /// 分栏尺寸/档位变化后由宿主调用：用最新 `controller.env` 重跑一次渲染。
  Future<void> refreshEnv() => _render();

  final List<PluginEventSubscription> _eventSubscriptions =
      <PluginEventSubscription>[];
  bool _subscriptionsAttached = false;
  int _renderSeq = 0;
  bool _disposed = false;

  /// 页面栈：进入下一页前的快照（组件树、state、form）。
  final List<_PluginScriptPageFrame> _pageStack = <_PluginScriptPageFrame>[];
  String? _page;
  Map<String, Object?> _params;

  /// 当前页名；未使用页面栈时为 null。
  String? get currentPage => _page;

  bool get canGoBack => _pageStack.isNotEmpty;

  void attach(PluginUiController controller) {
    _controller = controller;
    controller.onActionCompleted = (_) => _render();
  }

  Future<void> load() async {
    final controller = _controller;
    if (controller == null || _disposed) {
      return;
    }
    await _attachSubscriptions(controller);
    if (_disposed) {
      return;
    }
    final request = _request(controller);
    try {
      final result = await engine.onLoad(request);
      if (result != null && !_disposed) {
        if (!result.ok) {
          controller.error = result.message?.trim().isNotEmpty == true
              ? result.message
              : (result.code ?? '插件加载失败');
          controller.notifyStateChanged();
          return;
        }
        controller.state.addAll(result.state);
        controller.form.addAll(result.form);
        final toast = result.toast;
        if (toast != null && toast.isNotEmpty) {
          controller.onToast?.call(toast);
        }
        if (result.close) {
          if (_pageStack.isNotEmpty) {
            await back();
            return;
          }
          controller.closeRequested = true;
          return;
        }
      }
    } catch (error) {
      if (!_disposed) {
        controller.error = '插件加载失败：$error';
        controller.notifyStateChanged();
      }
      return;
    }
    await _render();
  }

  Future<void> _attachSubscriptions(PluginUiController controller) async {
    final bus = events;
    if (_subscriptionsAttached || bus == null) {
      return;
    }
    _subscriptionsAttached = true;
    final subscriptions = await engine.subscriptions();
    if (_disposed || controller != _controller) {
      return;
    }
    for (final subscription in subscriptions) {
      final handle = bus.subscribe(
        pluginId: pluginId,
        sourceId: subscription.source,
        channel: subscription.channel,
      );
      if (handle == null) {
        controller.reportSubscriptionError(
          '事件源「${subscription.source}」不存在，订阅 ${subscription.id} 未生效',
        );
        continue;
      }
      _eventSubscriptions.add(handle);
      handle.events.listen((event) {
        unawaited(
          controller.applyEvent(
            event,
            subscriptionId: subscription.id,
            onEvent: subscription.onEvent,
          ),
        );
      });
    }
  }

  /// 重载：QuickJS 引擎支持时先重建脚本上下文（丢弃 main.js 全局状态），
  /// 再重跑 onLoad + render。源码内容仍是安装时的 main.js。
  Future<void> reload() async {
    final engineReload = engine;
    if (engineReload is QuickJsPluginScriptEngine) {
      try {
        await engineReload.reload();
      } catch (error) {
        AppLogger.instance.warn('PluginScriptUi', '插件 $pluginId 热重载失败：$error');
      }
    }
    await load();
  }

  Future<void> _render() async {
    final controller = _controller;
    if (controller == null || _disposed) {
      return;
    }
    final seq = ++_renderSeq;
    final stopwatch = Stopwatch()..start();
    final result = await engine.render(_request(controller));
    stopwatch.stop();
    if (_disposed || controller != _controller || seq != _renderSeq) {
      return;
    }
    if (!result.ok) {
      controller.error = result.message.isEmpty
          ? '插件返回的界面无效'
          : '插件界面无效：${result.message}';
      controller.notifyStateChanged();
      return;
    }
    final nodeCount = countPluginUiNodes(result.root!);
    AppLogger.instance.debug(
      'PluginScriptUi',
      '插件 $pluginId 渲染完成：$nodeCount 节点，'
          '${stopwatch.elapsedMilliseconds} ms'
          '${_page == null ? '' : '（页 $_page）'}',
    );
    final previous = controller.document;
    final title = (result.title ?? '').trim().isEmpty
        ? fallbackTitle
        : result.title;
    final diff = diffPluginUiTrees(previous: previous.root, next: result.root!);
    if (!diff.changed && controller.error == null && previous.title == title) {
      // 渲染结果与当前页完全一致（常见于只改 state 不改界面的动作）：
      // 不替换文档，避免整页重建 2000 个节点。
      return;
    }
    controller.error = null;
    controller.replaceDocument(
      PluginUiDocument(
        schemaVersion: PluginUiDocument.supportedSchemaVersion,
        title: title,
        root: diff.root,
      ),
    );
  }

  PluginUiRenderRequest _request(PluginUiController controller) {
    return PluginUiRenderRequest(
      pluginId: pluginId,
      state: controller.state,
      form: controller.form,
      env: <String, Object?>{...env, ...controller.env},
      meta: <String, Object?>{
        if (_page != null) 'page': _page,
        if (_params.isNotEmpty) 'params': _params,
      },
    );
  }

  /// 打开下一页：先快照当前页，再用新 `ctx.meta.page` 重跑 onLoad + render。
  Future<void> navigate({
    required String page,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    final controller = _controller;
    if (controller == null || _disposed) {
      return;
    }
    final trimmed = page.trim();
    if (trimmed.isEmpty) {
      return;
    }
    _pageStack.add(
      _PluginScriptPageFrame(
        page: _page,
        params: _params,
        document: controller.document,
        state: Map<String, Object?>.of(controller.state),
        form: Map<String, Object?>.of(controller.form),
      ),
    );
    _page = trimmed;
    _params = Map<String, Object?>.unmodifiable(params);
    controller.error = null;
    controller.state.clear();
    controller.form.clear();
    await load();
  }

  /// 返回上一页：恢复快照并重绘（不重跑 onLoad）。
  Future<void> back() async {
    final controller = _controller;
    if (controller == null || _disposed || _pageStack.isEmpty) {
      return;
    }
    final frame = _pageStack.removeLast();
    _page = frame.page;
    _params = frame.params;
    controller.error = null;
    controller.state
      ..clear()
      ..addAll(frame.state);
    controller.form
      ..clear()
      ..addAll(frame.form);
    controller.replaceDocument(frame.document);
    controller.notifyStateChanged();
  }

  /// 拦截内置导航动作；其余动作交给原调度器。
  PluginActionDispatcher dispatcherFor(PluginActionDispatcher inner) =>
      _PluginScriptNavigatingDispatcher(this, inner);

  void dispose() {
    _disposed = true;
    for (final subscription in _eventSubscriptions) {
      subscription.cancel();
    }
    _eventSubscriptions.clear();
    _controller = null;
  }
}

/// 脚本 UI 页面宿主：复用静态页面的 busy/error/关闭逻辑，只替换根树来源。
class PluginScriptPageHost extends StatefulWidget {
  const PluginScriptPageHost({
    super.key,
    required this.pluginId,
    required this.fallbackTitle,
    required this.engine,
    required this.dispatcher,
    this.env = const <String, Object?>{},
    this.initialParams = const <String, Object?>{},
    this.imageResolver,
    this.events,
    this.onClose,
  });

  final String pluginId;
  final String fallbackTitle;
  final PluginUiScriptEngine engine;
  final PluginActionDispatcher dispatcher;
  final Map<String, Object?> env;

  /// 首次加载时透传给插件 `ctx.meta.params` 的参数（例如打开文件时的 path）。
  final Map<String, Object?> initialParams;
  final PluginImageResolver? imageResolver;
  final PluginEventBus? events;
  final VoidCallback? onClose;

  @override
  State<PluginScriptPageHost> createState() => _PluginScriptPageHostState();
}

class _PluginScriptPageHostState extends State<PluginScriptPageHost> {
  late PluginScriptUiSession _session;

  PluginScriptUiSession _createSession() {
    return PluginScriptUiSession(
      pluginId: widget.pluginId,
      engine: widget.engine,
      env: widget.env,
      fallbackTitle: widget.fallbackTitle,
      events: widget.events ?? PluginEventBus.instance,
      initialParams: widget.initialParams,
    );
  }

  @override
  void initState() {
    super.initState();
    _session = _createSession();
  }

  @override
  void didUpdateWidget(covariant PluginScriptPageHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 宿主重新打开同一插件时会重建调度器与脚本引擎；状态复用时必须同步重建会话，
    // 否则页面仍拿着已 dispose 的旧调度器，所有动作都会报「插件调度器已关闭」。
    if (!identical(oldWidget.engine, widget.engine) ||
        !identical(oldWidget.dispatcher, widget.dispatcher)) {
      _session.dispose();
      _session = _createSession();
    }
  }

  double? _lastWidth;
  double? _lastHeight;
  PaneLayoutClass? _lastLayoutClass;
  PluginPageViewportClass? _lastViewportClass;
  PaneRole? _lastPaneRole;

  static const PluginUiDocument _placeholder = PluginUiDocument(
    schemaVersion: 1,
    root: PluginUiNode(type: 'column'),
  );

  @override
  void dispose() {
    _session.dispose();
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
        final paneRole =
            PaneViewport.maybeOf(context)?.paneRole ?? PaneRole.single;
        final viewport = resolvePluginPageViewport(
          width: width,
          height: height,
          textScale: MediaQuery.textScalerOf(context).scale(1.0),
          previous: _lastLayoutClass,
          paneRole: paneRole,
        );
        final changed =
            _lastWidth != viewport.width ||
            _lastHeight != viewport.height ||
            _lastLayoutClass != viewport.layoutClass ||
            _lastViewportClass != viewport.viewportClass ||
            _lastPaneRole != viewport.paneRole;
        _lastWidth = viewport.width;
        _lastHeight = viewport.height;
        _lastLayoutClass = viewport.layoutClass;
        _lastViewportClass = viewport.viewportClass;
        _lastPaneRole = viewport.paneRole;
        if (changed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              unawaited(_session.refreshEnv());
            }
          });
        }
        return PluginPageHost(
          key: ValueKey<String>(
            '${identityHashCode(widget.engine)}:'
            '${identityHashCode(widget.dispatcher)}',
          ),
          pluginId: widget.pluginId,
          document: _placeholder,
          dispatcher: _session.dispatcherFor(widget.dispatcher),
          env: widget.env,
          imageResolver: widget.imageResolver,
          events: widget.events,
          autoLoad: false,
          onClose: widget.onClose,
          onBack: () {
            if (_session.canGoBack) {
              unawaited(_session.back());
              return;
            }
            widget.onClose?.call();
          },
          onControllerReady: (controller) async {
            _session.attach(controller);
            await _session.load();
          },
          onReload: (_) => _session.reload(),
        );
      },
    );
  }
}

/// 页面栈里的一帧：进入下一页前快照当前页的组件树、state 与 form。
final class _PluginScriptPageFrame {
  const _PluginScriptPageFrame({
    required this.page,
    required this.params,
    required this.document,
    required this.state,
    required this.form,
  });

  final String? page;
  final Map<String, Object?> params;
  final PluginUiDocument document;
  final Map<String, Object?> state;
  final Map<String, Object?> form;
}

/// 把 `ui.navigate` / `ui.back` 交给会话处理，其余动作透传。
///
/// 包装层必须保留原调度器的可选能力（状态通道、超时、释放），否则 keyGrid
/// 拿不到按键通道、页面 dispose 也不会释放 QuickJS/宿主会话。
final class _PluginScriptNavigatingDispatcher
    implements
        DisposablePluginActionDispatcher,
        PluginActionTimeoutProvider,
        PluginStateChannelProvider {
  const _PluginScriptNavigatingDispatcher(this.session, this.inner);

  final PluginScriptUiSession session;
  final PluginActionDispatcher inner;

  @override
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  }) async {
    switch (action) {
      case 'ui.navigate':
        final page = params['page'];
        if (page is! String || page.trim().isEmpty) {
          return const PluginActionResult.failure('ui.navigate 需要 page 参数');
        }
        final raw = params['params'];
        await session.navigate(
          page: page,
          params: raw is Map
              ? <String, Object?>{
                  for (final entry in raw.entries)
                    if (entry.key is String) entry.key as String: entry.value,
                }
              : const <String, Object?>{},
        );
        return const PluginActionResult(rerender: false);
      case 'ui.back':
        await session.back();
        return const PluginActionResult(rerender: false);
      default:
        return inner.dispatch(action, params, reporter: reporter);
    }
  }

  @override
  Duration? timeoutFor(String action) {
    final current = inner;
    if (current is PluginActionTimeoutProvider) {
      return (current as PluginActionTimeoutProvider).timeoutFor(action);
    }
    return null;
  }

  @override
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  }) {
    final current = inner;
    if (current is PluginStateChannelProvider) {
      return (current as PluginStateChannelProvider).channelFor(
        pluginId: pluginId,
        sessionId: sessionId,
        field: field,
      );
    }
    return null;
  }

  @override
  void dispose() {
    final current = inner;
    if (current is DisposablePluginActionDispatcher) {
      current.dispose();
    }
  }
}
