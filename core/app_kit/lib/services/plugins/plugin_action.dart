import 'dart:async';
import 'dart:io';

import 'package:lgroup_plugin_core/plugin_core.dart';

import 'plugin_event_bus.dart';
import 'plugin_session.dart';

/// 一次插件动作调用需要的宿主上下文。
final class PluginInvocationContext {
  const PluginInvocationContext({
    required this.pluginId,
    required this.dataDirectory,
    this.cleanup,
    this.permissions = const <String>{},
    this.principal = const PluginPrincipal(
      pluginId: '',
      trust: PluginTrust.local,
    ),
    this.exposure = PluginExposure.ui,
    this.reporter,
    this.sessions,
    this.events,
    this.manifest,
  });

  final String pluginId;
  final Directory dataDirectory;

  /// 调用方插件在 `manifest.permissions` 声明的权限；宿主动作可按需校验。
  final Set<String> permissions;

  /// 调用方身份与信任级别；注册表据此执行动作访问策略。
  final PluginPrincipal principal;

  /// 本次调用来自哪个入口（插件页 / 包内脚本 / 远程任务）。
  final PluginExposure exposure;

  /// 本次动作调用的进度上报与取消信号；非页面调用时可能为 null。
  final PluginActionReporter? reporter;

  /// 当前插件页持有的会话表；非页面调用时可能为 null。
  final PluginSessionStore? sessions;

  /// 宿主事件总线；动作可以往事件源推事件，订阅该源的页面会收到。
  final PluginEventBus? events;

  /// 调用方插件自己的 manifest；native 等需要包级声明的动作从这里取。
  ///
  /// 只由 `pluginDispatcherForEntry` 注入，不来自动作参数，避免脚本伪造。
  final PluginManifest? manifest;

  bool hasPermission(String permission) => permissions.contains(permission);

  /// 往事件源推一条事件；订阅该源的插件页会收到（不需要插件发起动作调用）。
  ///
  /// 默认推到通用源 [PluginEventBus.genericSourceId]；跨插件广播用这个源，
  /// 宿主自有事件源（如提醒到点）用各自的源 id。
  void publishEvent(
    String name, {
    Map<String, Object?> payload = const <String, Object?>{},
    String source = PluginEventBus.genericSourceId,
    String? channel,
  }) {
    events?.publish(source, name: name, payload: payload, channel: channel);
  }

  /// 启动一个跨动作常驻 job：动作可以先返回（把 `job.id` 写进 `state`），
  /// 之后继续通过返回的句柄上报进度，直到 [PluginJobHandle.complete] /
  /// [PluginJobHandle.fail] 或页面取消。没有 reporter 时返回 null。
  PluginJobHandle? startJob(String name, {void Function()? onCancel}) {
    return reporter?.startJob(name, onCancel: onCancel);
  }

  /// 打开一个跨动作会话；插件只在页面 `state` 里保存返回的 `id`。
  PluginSessionHandle openSession({
    required String kind,
    required Object? value,
    FutureOr<void> Function()? onDispose,
  }) {
    final store = sessions;
    if (store == null) {
      throw const PluginSessionException('当前调用没有可用的会话表');
    }
    return store.open(
      pluginId: pluginId,
      kind: kind,
      value: value,
      onDispose: onDispose,
    );
  }

  /// 按句柄 id 取回本插件会话里的资源；不存在或类型不符时返回 null。
  T? sessionValue<T>(String id, {String? kind}) {
    return sessions?.value<T>(pluginId, id, kind: kind);
  }

  /// 取回会话句柄本身（校验插件归属）；不存在时返回 null。
  PluginSessionHandle? findSession(String id) {
    return sessions?.find(pluginId, id);
  }

  /// 关闭本插件的指定会话；不存在或不属于本插件时返回 false。
  Future<bool> closeSession(String id) async {
    final store = sessions;
    if (store == null) {
      return false;
    }
    return store.close(pluginId, id);
  }

  /// 当前动作是否已被页面取消；耗时动作应在循环里检查并尽快返回。
  bool get isCancelled => reporter?.isCancelled ?? false;

  /// 把增量状态/表单/轻提示上报给页面（浅合并，不覆盖未提及的键）。
  void report({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    reporter?.report(state: state, form: form, toast: toast);
  }

  /// 绑定本次调用专用 reporter 后的副本（注册表按调用注入）。
  PluginInvocationContext withReporter(PluginActionReporter? reporter) {
    return PluginInvocationContext(
      pluginId: pluginId,
      dataDirectory: dataDirectory,
      cleanup: cleanup,
      permissions: permissions,
      principal: principal,
      exposure: exposure,
      reporter: reporter,
      sessions: sessions,
      events: events,
      manifest: manifest,
    );
  }

  /// 调用方插件包内 `manifest.cleanup` 解析出的清理规则；没有声明时为空。
  ///
  /// 只来自插件自己的包，不允许通过动作参数传入，避免脚本伪造删除目标。
  final PluginCleanupSpec? cleanup;
}

/// 宿主实现的一个动作；插件只引用 [id]。
abstract interface class PluginActionHandler {
  String get id;

  Future<PluginActionResult> invoke(
    PluginInvocationContext context,
    Map<String, Object?> params,
  );
}

/// 插件动作的宿主侧契约。
///
/// 动作由宿主用 Dart 实现（随 App 发版）；插件只在 `manifest.uses` 与
/// `ui.json` 里引用动作 id。这里定义执行结果与调度接口，渲染器只依赖它。
final class PluginActionResult {
  const PluginActionResult({
    this.ok = true,
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
    this.toast,
    this.close = false,
    this.rerender = true,
    this.code,
    this.message,
  });

  const PluginActionResult.failure(this.message, {this.code})
    : ok = false,
      state = const <String, Object?>{},
      form = const <String, Object?>{},
      toast = null,
      close = false,
      rerender = false;

  final bool ok;

  /// 浅合并进页面 `state`。
  final Map<String, Object?> state;

  /// 浅合并进页面 `form`（`onLoad` 用它初始化表单）。
  final Map<String, Object?> form;

  final String? toast;
  final bool close;

  /// 动作完成后是否让脚本 UI 重新渲染；静态 `ui.json` 页面忽略此字段。
  final bool rerender;

  final String? code;
  final String? message;
}

/// 插件动作默认超时；耗时动作可以在宿主动作上实现 [PluginActionTimeoutAware]
/// 声明更长的超时（页面控制器据此放宽 `.timeout`）。
const Duration defaultPluginActionTimeout = Duration(seconds: 10);

/// 页面控制器内建的重新加载动作：静态页面重跑 `onLoad`，脚本 UI 重跑
/// `pluginUi.onLoad` + `render`。由宿主页面实现，不注册到动作表。
const String pluginReloadActionId = 'plugin.reload';

/// 一次动作执行期间上报给页面的增量进度。
///
/// `state` / `form` 会浅合并进页面状态；`toast` 非空时弹轻提示。
final class PluginActionProgress {
  const PluginActionProgress({
    this.action = '',
    this.state = const <String, Object?>{},
    this.form = const <String, Object?>{},
    this.toast,
  });

  final String action;
  final Map<String, Object?> state;
  final Map<String, Object?> form;
  final String? toast;
}

/// 跨动作常驻 job 的句柄：动作返回后仍可通过它推送状态，直到结束。
///
/// 由页面控制器创建（动作里用 `context.startJob(name)` 获取）；job 不做脚本
/// 暴露，只有 Dart 宿主动作能持有。取消只是信号，宿主动作应在 `onCancel`
/// 或 [isCancelled] 中尽快收尾并调用 [complete] / [fail]。
abstract interface class PluginJobHandle {
  /// 页面内唯一的 job id，可写进 `state` 给按钮的 `ui.cancel` 使用。
  String get id;

  /// 创建时声明的 job 名称（如 `scan` / `clean`）。
  String get name;

  /// 页面是否已取消该 job。
  bool get isCancelled;

  /// 上报增量状态/表单/轻提示（浅合并）。
  void report({
    Map<String, Object?> state,
    Map<String, Object?> form,
    String? toast,
  });

  /// 正常结束：可带最后一轮状态，结束后句柄失效。
  void complete({
    Map<String, Object?> state,
    Map<String, Object?> form,
    String? toast,
  });

  /// 异常结束：把错误显示到页面错误条，结束后句柄失效。
  void fail(
    String message, {
    String? code,
    Map<String, Object?> state,
    Map<String, Object?> form,
  });
}

typedef PluginJobStarter = PluginJobHandle Function(
  String name, {
  void Function()? onCancel,
});

/// 页面控制器为单次动作调用创建的进度/取消通道。
///
/// 宿主动作通过 `context.report(...)` 上报增量状态，并用 `context.isCancelled`
/// 响应页面取消（`ui.cancel`）；一次性动作不需要关心它。需要动作返回后继续
/// 推送时用 [startJob] 创建常驻 job 句柄。
final class PluginActionReporter {
  PluginActionReporter({
    required this.action,
    this.onProgress,
    this.onStartJob,
  });

  final String action;
  final void Function(PluginActionProgress progress)? onProgress;
  final PluginJobStarter? onStartJob;
  bool _cancelled = false;

  /// 页面是否已请求取消本次调用。
  bool get isCancelled => _cancelled;

  /// 取消本次调用；之后 [report] 不再向上传递，由动作自行尽快返回。
  void cancel() {
    _cancelled = true;
  }

  /// 启动常驻 job；当前调用已取消或没有 job 通道时返回 null。
  PluginJobHandle? startJob(String name, {void Function()? onCancel}) {
    if (_cancelled) {
      return null;
    }
    return onStartJob?.call(name, onCancel: onCancel);
  }

  /// 上报增量进度；三个字段都为空时忽略。
  void report({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    if (_cancelled) {
      return;
    }
    if (state.isEmpty && form.isEmpty && (toast == null || toast.isEmpty)) {
      return;
    }
    onProgress?.call(
      PluginActionProgress(
        action: action,
        state: state,
        form: form,
        toast: toast,
      ),
    );
  }
}

/// 宿主如何执行一个动作；S3 的 `PluginUiActionRegistry` 会实现它。
abstract interface class PluginActionDispatcher {
  Future<PluginActionResult> dispatch(
    String action,
    Map<String, Object?> params, {
    PluginActionReporter? reporter,
  });
}

/// 调度器可选实现的超时查询。
///
/// 返回 null 表示使用页面默认超时；宿主动作（例如扫描/清理本机文件）可以通过
/// [PluginActionTimeoutAware] 声明更长超时，脚本动作仍沿用引擎自身超时。
abstract interface class PluginActionTimeoutProvider {
  Duration? timeoutFor(String action);
}

/// 耗时宿主动作的标记：宿主动作实现它来声明自己的超时。
abstract interface class PluginActionTimeoutAware {
  Duration get timeout;
}

/// 宿主动作自定义调用方策略；没有实现时使用 Host API spec 里的 `access`。
///
/// 生产动作应把策略写在 `plugin_core` 的 `PluginHostActionSpec`，让文档、宿主
/// 与调用方共用一份；这个接口只留给测试替身或尚未登记 spec 的动作。
abstract interface class PluginActionPolicyAware
    implements PluginActionHandler {
  PluginActionAccess get access;
}

/// 宿主动作声明自己依赖的 `manifest.permissions`。
///
/// 注册表在调度前统一校验；插件没有在 manifest 里声明对应权限时直接返回
/// `permission_missing`，不再只依赖各动作自己零散地检查。动作需要新增权限时
/// 实现这个接口，并在官方插件的 manifest 里同步声明。
abstract interface class PluginActionPermissionAware {
  Set<String> get requiredPermissions;
}

/// 需要释放资源的调度器：持有 QuickJS 实例的脚本调度器在页面关闭时实现它。
///
/// 纯 Dart 注册表调度器无状态，不需要实现这个接口。
abstract interface class DisposablePluginActionDispatcher
    implements PluginActionDispatcher {
  void dispose();
}
