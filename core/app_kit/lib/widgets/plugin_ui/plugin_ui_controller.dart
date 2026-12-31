import 'dart:async';
import 'dart:convert';

import 'package:lgroup_plugin_core/plugin_core.dart';
import 'package:flutter/foundation.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 一个插件页面的运行态：`state`（宿主数据）、`form`（用户输入）、
/// `ui`（busy/error）与动作调度。
///
/// 渲染器只读这里；所有写入都走 [setFormValue] 或动作返回的 `state/form`。
class PluginUiController extends ChangeNotifier {
  PluginUiController({
    required this.pluginId,
    required this.document,
    required this.dispatcher,
    Map<String, Object?> env = const <String, Object?>{},
    Map<String, Object?> initialState = const <String, Object?>{},
    Map<String, Object?> initialForm = const <String, Object?>{},
    this.onToast,
    this.onActionCompleted,
  }) : _env = Map<String, Object?>.unmodifiable(env),
       state = <String, Object?>{...initialState},
       form = <String, Object?>{...initialForm};

  /// 历史默认值；实际超时先问调度器（宿主动作可声明更长超时）。
  static const Duration actionTimeout = defaultPluginActionTimeout;

  Duration _timeoutFor(String action) {
    final current = dispatcher;
    if (current is PluginActionTimeoutProvider) {
      return (current as PluginActionTimeoutProvider).timeoutFor(action) ??
          actionTimeout;
    }
    return actionTimeout;
  }

  final String pluginId;
  PluginUiDocument document;
  final PluginActionDispatcher dispatcher;

  Map<String, Object?> _env;

  /// 宿主环境参数（`env.compact` / `env.brightness` / `env.surface` …）。
  Map<String, Object?> get env => _env;

  /// 明暗主题切换后由宿主更新环境参数。
  ///
  /// 之前 `env` 只能在构造时给定，主题切换后插件仍按旧值调色，卡片要等到
  /// 下一个 tick 周期才换色。更新后立即通知渲染器刷新。
  void updateEnv(Map<String, Object?> values) {
    if (values.isEmpty) {
      return;
    }
    var changed = false;
    for (final entry in values.entries) {
      if (_env[entry.key] != entry.value) {
        changed = true;
        break;
      }
    }
    if (!changed) {
      return;
    }
    _env = Map<String, Object?>.unmodifiable(<String, Object?>{
      ..._env,
      ...values,
    });
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 卡片宿主在 LayoutBuilder 里拿到真实槽位尺寸后调用：只更新环境值，
  /// 不触发通知（宿主正在 build，随后会直接用新 env 渲染子树）。
  ///
  /// 返回是否有值变化，宿主据此决定是否重跑一次卡片 tick。
  bool updateEnvSilently(Map<String, Object?> values) {
    if (values.isEmpty) {
      return false;
    }
    var changed = false;
    for (final entry in values.entries) {
      if (_env[entry.key] != entry.value) {
        changed = true;
        break;
      }
    }
    if (!changed) {
      return false;
    }
    _env = Map<String, Object?>.unmodifiable(<String, Object?>{
      ..._env,
      ...values,
    });
    return true;
  }

  final void Function(String message)? onToast;

  /// 动作完成并合并 state/form 后触发；脚本 UI 用它重渲染。
  FutureOr<void> Function(PluginActionResult result)? onActionCompleted;

  /// `plugin.reload` 的实现；由页面宿主绑定。
  FutureOr<void> Function()? onReloadRequested;

  /// 脚本 UI 每次渲染后替换当前页面文档。
  void replaceDocument(PluginUiDocument next) {
    if (_disposed) {
      return;
    }
    document = next;
    notifyListeners();
  }

  final Map<String, Object?> state;
  final Map<String, Object?> form;

  /// 页面生命周期内的本地状态（不落盘，也不随动作结果合并）。
  final Map<String, Object?> local = <String, Object?>{};

  final Set<String> _inFlight = <String>{};
  final Map<String, PluginActionReporter> _inFlightReporters =
      <String, PluginActionReporter>{};
  final Map<String, _ControllerJob> _jobs = <String, _ControllerJob>{};
  final Map<String, _PendingDebounce> _debounces = <String, _PendingDebounce>{};
  int _busyCount = 0;
  bool _manualBusy = false;
  int _jobSeq = 0;
  bool _disposed = false;

  /// 当前仍存活的跨动作 job 数量（诊断/测试用）。
  int get activeJobCount => _jobs.length;

  /// 按 job id 取句柄；不存在时返回 null。
  PluginJobHandle? jobById(String id) => _jobs[id];

  /// 是否有任意动作正在执行；用于页面顶部进度条与 `ui.busy` 绑定。
  ///
  /// 与 v1 不同，动作之间不再互斥：并发动作各自独立，只有同一个
  /// `action + 解析后的 params` 正在执行时才会被去重（见 [isBusy]）。
  bool get busy => _busyCount > 0 || _manualBusy;
  String? error;
  bool closeRequested = false;

  /// 指定的动作调用是否正在执行。
  bool isBusy(String action, [Map<String, Object?> params = const {}]) {
    return _inFlight.contains(_actionKey(action, params));
  }

  String _actionKey(String action, Map<String, Object?> params) {
    try {
      return '$action|${jsonEncode(params)}';
    } catch (_) {
      return '$action|$params';
    }
  }

  /// 页面打开时执行一次 `onLoad`。
  Future<void> load() async {
    final onLoad = document.onLoad;
    if (onLoad == null) {
      notifyListeners();
      return;
    }
    await _run(onLoad);
  }

  Future<void> dispatch(PluginUiActionRef action) async {
    await _run(action);
  }

  /// 统一动作入口：应用 `action.timeoutMs` / `action.debounceMs` 后执行。
  ///
  /// [params] 是已经解析好的参数（列表项在项上下文里解析后再交给页面主控制器）。
  /// 返回是否成功；被去抖取代或被去重时返回 false。
  Future<bool> dispatchPrepared(
    PluginUiActionRef action,
    Map<String, Object?> params,
  ) async {
    return _runActionTree(action, params);
  }

  /// 只执行动作本身（应用 timeout/debounce/retry），不展开 its `then` 链。
  ///
  /// 列表项视图需要在自己的 `item.*` 上下文中解析 `then` 动作参数，
  /// 因此先调用这里完成首动作，再自行递归后续 `then`。
  Future<bool> dispatchPreparedStep(
    PluginUiActionRef action,
    Map<String, Object?> params,
  ) async {
    if (_disposed) {
      return false;
    }
    final timeout = _effectiveTimeout(action);
    final debounceMs = action.debounceMs;
    final retry = action.retry;
    final retryCount = retry != null && retry > 0
        ? retry.clamp(0, 3).toInt()
        : 0;
    if (debounceMs != null && debounceMs > 0) {
      return _debounceAndRun(action, params, timeout, debounceMs, retryCount);
    }
    return _runPrepared(
      action.action,
      params,
      timeout: timeout,
      retry: retryCount,
    );
  }

  Future<bool> _runActionTree(
    PluginUiActionRef action,
    Map<String, Object?> params, {
    Object? event,
  }) async {
    final ok = await dispatchPreparedStep(action, params);
    if (!ok || _disposed) {
      return false;
    }
    for (final next in action.then) {
      if (_disposed) {
        return false;
      }
      final resolved = resolveValue(next.params, event: event);
      final nextParams = resolved is Map<String, Object?>
          ? resolved
          : const <String, Object?>{};
      final nextOk = await _runActionTree(next, nextParams, event: event);
      if (!nextOk) {
        return false;
      }
    }
    return true;
  }

  Future<bool> _debounceAndRun(
    PluginUiActionRef action,
    Map<String, Object?> params,
    Duration timeout,
    int debounceMs,
    int retry,
  ) {
    final key = _debounceKey(action.action, params);
    final previous = _debounces.remove(key);
    if (previous != null) {
      previous.timer.cancel();
      if (!previous.completer.isCompleted) {
        previous.completer.complete(false);
      }
    }
    final completer = Completer<bool>();
    late final Timer timer;
    timer = Timer(Duration(milliseconds: debounceMs), () {
      final pending = _debounces[key];
      if (pending == null || pending.completer != completer) {
        return;
      }
      _debounces.remove(key);
      unawaited(
        _runPrepared(
          action.action,
          params,
          timeout: timeout,
          retry: retry,
        ).then(
          (result) {
            if (!completer.isCompleted) {
              completer.complete(result);
            }
          },
          onError: (_) {
            if (!completer.isCompleted) {
              completer.complete(false);
            }
          },
        ),
      );
    });
    _debounces[key] = _PendingDebounce(timer: timer, completer: completer);
    return completer.future;
  }

  Duration _effectiveTimeout(PluginUiActionRef action) {
    final raw = action.timeoutMs;
    if (raw != null) {
      return Duration(milliseconds: raw.clamp(100, 600000));
    }
    return _timeoutFor(action.action);
  }

  /// 去抖 key：同一动作 + 同一参数；忽略顶层 value/event（输入框每次新值
  /// 不应打断去抖窗口）。
  String _debounceKey(String action, Map<String, Object?> params) {
    final filtered = <String, Object?>{};
    for (final entry in params.entries) {
      if (entry.key == 'value' || entry.key == 'event') {
        continue;
      }
      filtered[entry.key] = entry.value;
    }
    return _actionKey(action, filtered);
  }

  /// 顺序执行一组动作；任一动作失败/超时/异常即停止后续。
  Future<void> dispatchAll(List<PluginUiActionRef> actions) async {
    for (final action in actions) {
      final ok = await _run(action);
      if (!ok) {
        return;
      }
    }
  }

  /// 控件事件：用 `{'value': value, 'checked': value}` 事件上下文解析
  /// `action.params`（支持 `{{event.value}}` / `{{event.checked}}`）后执行动作。
  Future<void> dispatchEvent(
    PluginUiActionRef action, {
    required Object? value,
  }) {
    final event = <String, Object?>{'value': value, 'checked': value};
    return _run(action, event: event);
  }

  /// 后台 tick 使用：不切换 busy、不弹 toast/关闭，只把结果合并进 `state`。
  ///
  /// 卡片定时刷新失败时由调用方退避；这里的异常也转成失败结果，不冒泡。
  Future<PluginActionResult> runSilently(
    String action, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) async {
    final resolved = resolveValue(params);
    final arguments = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    try {
      final result = await dispatcher
          .dispatch(action, arguments)
          .timeout(_timeoutFor(action));
      state.addAll(result.state);
      form.addAll(result.form);
      _mergeResultFields(result);
      if (!result.ok) {
        final message = result.message;
        error = message != null && message.trim().isNotEmpty
            ? message
            : (result.code ?? '动作执行失败');
      } else {
        error = null;
      }
      if (!_disposed) {
        notifyListeners();
      }
      return result;
    } on TimeoutException {
      error = '动作超时，请重试';
      if (!_disposed) {
        notifyListeners();
      }
      return const PluginActionResult.failure('动作超时，请重试', code: 'timeout');
    } catch (exception) {
      error = '动作执行失败：$exception';
      if (!_disposed) {
        notifyListeners();
      }
      return PluginActionResult.failure(
        '动作执行失败：$exception',
        code: 'action_failed',
      );
    }
  }

  Future<bool> _run(PluginUiActionRef action, {Object? event}) async {
    final resolved = resolveValue(action.params, event: event);
    final params = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    return _runActionTree(action, params, event: event);
  }

  Future<bool> _runPrepared(
    String action,
    Map<String, Object?> params, {
    required Duration timeout,
    int retry = 0,
  }) async {
    if (_disposed) {
      return false;
    }
    // 关闭是页面行为，不需要注册动作实现。
    if (action == 'ui.close') {
      closeRequested = true;
      notifyListeners();
      return true;
    }
    if (action == 'ui.cancel') {
      cancelAction(params);
      return true;
    }
    if (action == 'ui.set_form') {
      setFormFields(params);
      return true;
    }
    if (action == 'ui.set_busy') {
      final rawValue = params['value'];
      _manualBusy = rawValue is bool ? rawValue : true;
      if (!_disposed) {
        notifyListeners();
      }
      return true;
    }
    if (action == pluginReloadActionId) {
      final reload = onReloadRequested;
      if (reload != null) {
        await Future<void>.sync(reload);
      }
      return true;
    }
    return _runResolvedChecked(action, params, timeout: timeout, retry: retry);
  }

  /// 取消在途动作与常驻 job（`ui.cancel` 也走这里）。
  ///
  /// `params` 可带 `job`（job id，只取消该 job）、`action`（目标动作 id）与
  /// `params`（目标参数组合）：只给 `action` 时取消该动作的全部在途调用与
  /// 同名 job；`action` + `params` 只取消参数完全相同的那次调用；都不给时
  /// 取消全部在途动作与 job。取消只是置位信号，宿主动作通过
  /// `context.isCancelled` / job 的 `onCancel` 自行尽快收尾。
  void cancelAction([Map<String, Object?> params = const <String, Object?>{}]) {
    final rawJob = params['job'];
    final jobId = rawJob is String && rawJob.trim().isNotEmpty
        ? rawJob.trim()
        : null;
    final rawAction = params['action'];
    final action = rawAction is String && rawAction.trim().isNotEmpty
        ? rawAction.trim()
        : null;
    if (jobId != null) {
      _jobs[jobId]?.cancel();
      notifyListeners();
      return;
    }
    final rawParams = params['params'];
    Map<String, Object?>? targetParams;
    if (rawParams is Map) {
      targetParams = <String, Object?>{
        for (final entry in rawParams.entries)
          if (entry.key is String) entry.key as String: entry.value,
      };
    }
    final expectedKey = action != null && targetParams != null
        ? _actionKey(action, targetParams)
        : null;
    for (final key in _inFlight.toList()) {
      final reporter = _inFlightReporters[key];
      if (reporter == null) {
        continue;
      }
      if (action != null && reporter.action != action) {
        continue;
      }
      if (expectedKey != null && key != expectedKey) {
        continue;
      }
      reporter.cancel();
    }
    if (targetParams == null) {
      for (final job in _jobs.values.toList()) {
        if (action != null && job.action != action) {
          continue;
        }
        job.cancel();
      }
    }
    notifyListeners();
  }

  _ControllerJob _startJob(
    String action,
    String name,
    void Function()? onCancel,
  ) {
    final id = 'job_${++_jobSeq}';
    final job = _ControllerJob(
      id: id,
      name: name,
      action: action,
      onProgress: _applyProgress,
      onFail: _applyJobFailure,
      onFinish: (finished) {
        _jobs.remove(finished.id);
      },
      onCancel: onCancel,
    );
    _jobs[id] = job;
    return job;
  }

  void _applyJobFailure(
    String message,
    String? code,
    Map<String, Object?> state,
    Map<String, Object?> form,
  ) {
    if (_disposed) {
      return;
    }
    this.state.addAll(state);
    this.form.addAll(form);
    error = message.trim().isNotEmpty ? message : (code ?? '动作执行失败');
    notifyListeners();
  }

  void _applyProgress(PluginActionProgress progress) {
    if (_disposed) {
      return;
    }
    state.addAll(progress.state);
    form.addAll(progress.form);
    final toast = progress.toast;
    if (toast != null && toast.isNotEmpty) {
      onToast?.call(toast);
    }
    notifyListeners();
  }

  /// 用已经解析好的参数执行动作。
  ///
  /// `list` 模板里的按钮先在自己的项上下文解析 `{{item.xxx}}`，再交给页面主
  /// 控制器执行，保证动作返回的 `state` / `form` 能刷新整页。
  Future<void> dispatchResolved(String action, Map<String, Object?> params) {
    return _runResolved(action, params);
  }

  /// 用已经解析好的参数执行动作，并返回是否成功（失败/超时/异常均为 false）。
  Future<bool> dispatchResolvedChecked(
    String action,
    Map<String, Object?> params,
  ) {
    return _runResolvedChecked(action, params);
  }

  /// 宿主主动推送的事件：更新页面状态，并按声明调用处理动作（handler）。
  ///
  /// 事件不来自插件的动作调用，而是宿主在订阅源上产生后直接推给页面：
  ///
  /// - 负载写到 `state.events.<订阅 id>`（信封格式，见 [PluginEvent.toEnvelope]）；
  /// - 最近一条事件同时写到 `state.lastEvent`，累计条数写到 `state.eventCount`；
  /// - 声明了 `onEvent` 时，用信封的 `event` 字段调用该动作。
  Future<void> applyEvent(
    PluginEvent event, {
    required String subscriptionId,
    PluginUiActionRef? onEvent,
  }) async {
    if (_disposed) {
      return;
    }
    final envelope = event.toEnvelope();
    final events = _eventMap();
    events[subscriptionId] = envelope;
    state['events'] = events;
    state['lastEvent'] = envelope;
    final count = (state['eventCount'] as num?)?.toInt() ?? 0;
    state['eventCount'] = count + 1;
    notifyListeners();

    if (onEvent == null) {
      return;
    }
    final resolved = resolveValue(onEvent.params);
    final params = resolved is Map<String, Object?>
        ? <String, Object?>{...resolved}
        : <String, Object?>{};
    params['event'] = envelope;
    await dispatchPrepared(onEvent, params);
  }

  Map<String, Object?> _eventMap() {
    final existing = state['events'];
    if (existing is Map) {
      final copy = <String, Object?>{};
      for (final entry in existing.entries) {
        if (entry.key is String) {
          copy[entry.key as String] = entry.value;
        }
      }
      return copy;
    }
    return <String, Object?>{};
  }

  Future<void> _runResolved(String action, Map<String, Object?> params) async {
    await _runResolvedChecked(action, params);
  }

  Future<bool> _runResolvedChecked(
    String action,
    Map<String, Object?> params, {
    Duration? timeout,
    int retry = 0,
  }) async {
    if (_disposed) {
      return false;
    }
    final key = _actionKey(action, params);
    if (_inFlight.contains(key)) {
      return false;
    }
    final reporter = PluginActionReporter(
      action: action,
      onProgress: _applyProgress,
      onStartJob: (name, {onCancel}) => _startJob(action, name, onCancel),
    );
    _inFlight.add(key);
    _inFlightReporters[key] = reporter;
    _busyCount += 1;
    error = null;
    notifyListeners();
    var succeeded = false;
    try {
      final attempts = 1 + retry.clamp(0, 3).toInt();
      PluginActionResult? result;
      TimeoutException? timedOut;
      Object? failure;
      for (var attempt = 0; attempt < attempts; attempt++) {
        try {
          result = await dispatcher
              .dispatch(action, params, reporter: reporter)
              .timeout(timeout ?? _timeoutFor(action));
          if (result.ok || attempt == attempts - 1) {
            break;
          }
          result = null;
        } on TimeoutException catch (exception) {
          if (attempt == attempts - 1) {
            timedOut = exception;
            break;
          }
          result = null;
        } catch (exception) {
          if (attempt == attempts - 1) {
            failure = exception;
            break;
          }
          result = null;
        }
        if (_disposed) {
          return false;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if (_disposed) {
          return false;
        }
      }
      if (_disposed) {
        return false;
      }
      if (result != null) {
        state.addAll(result.state);
        form.addAll(result.form);
        _mergeResultFields(result);
        final toast = result.toast;
        if (toast != null && toast.isNotEmpty) {
          onToast?.call(toast);
        }
        if (result.close) {
          closeRequested = true;
        }
        if (!result.ok) {
          final message = result.message;
          error = message != null && message.trim().isNotEmpty
              ? message
              : (result.code ?? '动作执行失败');
        } else {
          succeeded = true;
        }
        final hook = onActionCompleted;
        if (hook != null &&
            result.ok &&
            result.rerender &&
            !closeRequested &&
            !_disposed) {
          await hook(result);
        }
      } else if (timedOut != null) {
        if (!_disposed) {
          error = '动作超时，请重试';
        }
      } else if (failure != null) {
        if (!_disposed) {
          error = '动作执行失败：$failure';
        }
      }
    } finally {
      _inFlight.remove(key);
      _inFlightReporters.remove(key);
      _busyCount -= 1;
      if (!_disposed) {
        notifyListeners();
      }
    }
    return succeeded;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final pending in _debounces.values) {
      pending.timer.cancel();
      if (!pending.completer.isCompleted) {
        pending.completer.complete(false);
      }
    }
    _debounces.clear();
    _pathCache.clear();
    for (final reporter in _inFlightReporters.values) {
      reporter.cancel();
    }
    for (final job in _jobs.values.toList()) {
      job.cancel();
    }
    _jobs.clear();
    super.dispose();
  }

  /// 宿主直接改了 [state] / [form] 后通知渲染器刷新。
  ///
  /// 正常写入仍应走 [setFormValue] 或动作返回的 `state` / `form`；这个方法
  /// 只给"外部数据源注入"用，例如数据大盘把快照指标写进 `state.metrics`。
  void notifyStateChanged() => notifyListeners();

  /// 调试快照：当前 state/form/local/ui 加 UI 结构树摘要（供调试工具/日志）。
  Map<String, Object?> debugSnapshot() {
    return <String, Object?>{
      'pluginId': pluginId,
      'state': state,
      'form': form,
      'local': local,
      'ui': <String, Object?>{'busy': busy, 'error': error},
      'tree': describePluginUiTree(document.root),
    };
  }

  /// 订阅建立失败等宿主侧问题的提示（写进页面错误条）。
  void reportSubscriptionError(String message) {
    if (_disposed) {
      return;
    }
    error = message;
    notifyListeners();
  }

  /// 解析 `state.foo` / `form.mottos.0`；缺失返回 null。
  final Map<String, List<String>> _pathCache = <String, List<String>>{};

  List<String> _segmentsOf(String path) {
    final key = path.trim();
    return _pathCache.putIfAbsent(key, () => key.split('.'));
  }

  Object? resolvePath(String path, {Object? item, Object? event}) {
    final segments = _segmentsOf(path);
    if (segments.length < 2) {
      return null;
    }
    Object? current = switch (segments.first) {
      'state' => state,
      'form' => form,
      'local' => local,
      'ui' => <String, Object?>{'busy': busy, 'error': error},
      'env' => env,
      'item' => item,
      'event' => event,
      _ => null,
    };
    for (final segment in segments.skip(1)) {
      if (current is Map) {
        current = current[segment];
      } else if (current is List) {
        final index = int.tryParse(segment);
        if (index == null || index < 0 || index >= current.length) {
          return null;
        }
        current = current[index];
      } else {
        return null;
      }
    }
    return current;
  }

  /// 递归解析动作参数里的 `{{path}}`；整串绑定保留原始类型。
  Object? resolveValue(Object? value, {Object? item, Object? event}) {
    if (value is String) {
      return _resolveTemplate(value, item: item, event: event);
    }
    if (value is List) {
      return <Object?>[
        for (final entry in value)
          resolveValue(entry, item: item, event: event),
      ];
    }
    if (value is Map) {
      final result = <String, Object?>{};
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is String) {
          result[key] = resolveValue(entry.value, item: item, event: event);
        }
      }
      return result;
    }
    return value;
  }

  static final RegExp _templatePattern = RegExp(r'\{\{([^{}]*)\}\}');

  /// 字符串模板：`{{path}}` 可以混在普通文字里，也可以整串只占一个占位符。
  ///
  /// 整串只有一个占位符时返回原始类型（数字/布尔/数组），方便直接作为动作
  /// 参数；混排时把每个值转成文本再拼接。
  Object? _resolveTemplate(String input, {Object? item, Object? event}) {
    final matches = _templatePattern.allMatches(input).toList();
    if (matches.isEmpty) {
      return input;
    }
    if (matches.length == 1 &&
        matches.single.start == 0 &&
        matches.single.end == input.length) {
      return _evaluateTemplate(
        matches.single.group(1)!.trim(),
        item: item,
        event: event,
      );
    }
    final buffer = StringBuffer();
    var cursor = 0;
    for (final match in matches) {
      buffer.write(input.substring(cursor, match.start));
      buffer.write(
        _templateText(
          _evaluateTemplate(match.group(1)!.trim(), item: item, event: event),
        ),
      );
      cursor = match.end;
    }
    buffer.write(input.substring(cursor));
    return buffer.toString();
  }

  /// 表达式：`路径` 或 `路径 | 转换(参数)`；转换只认固定白名单。
  Object? _evaluateTemplate(String expression, {Object? item, Object? event}) {
    final parts = expression.split('|');
    final path = parts.first.trim();
    if (path.isEmpty) {
      return null;
    }
    var value = resolvePath(path, item: item, event: event);
    for (final raw in parts.skip(1)) {
      value = _applyTemplateTransform(value, raw.trim());
    }
    return value;
  }

  Object? _applyTemplateTransform(Object? value, String transform) {
    if (transform.isEmpty) {
      return value;
    }
    final hasArgument = transform.contains('(') && transform.endsWith(')');
    final name = hasArgument
        ? transform.substring(0, transform.indexOf('(')).trim()
        : transform;
    final rawArgument = hasArgument
        ? transform
              .substring(transform.indexOf('(') + 1, transform.length - 1)
              .trim()
        : null;
    switch (name) {
      case 'len':
        if (value is String) {
          return value.runes.length;
        }
        if (value is List) {
          return value.length;
        }
        if (value is Map) {
          return value.length;
        }
        return 0;
      case 'upper':
        return value is String ? value.toUpperCase() : value;
      case 'lower':
        return value is String ? value.toLowerCase() : value;
      case 'trim':
        return value is String ? value.trim() : value;
      case 'join':
        final separator = _templateText(_templateArgument(rawArgument));
        if (value is List) {
          return value.map(_templateText).join(separator);
        }
        return _templateText(value);
      case 'default':
        final fallback = _templateArgument(rawArgument);
        if (value == null || (value is String && value.trim().isEmpty)) {
          return fallback;
        }
        return value;
      case 'int':
        if (value is num) {
          return value.toInt();
        }
        return int.tryParse(_templateText(value));
      case 'float':
        if (value is num) {
          return value.toDouble();
        }
        return double.tryParse(_templateText(value));
      default:
        return value;
    }
  }

  /// 转换函数参数：支持 `'文本'` / `"文本"` / 数字 / true/false，其余按文本。
  Object? _templateArgument(String? raw) {
    if (raw == null) {
      return null;
    }
    final text = raw.trim();
    if (text.length >= 2 &&
        ((text.startsWith("'") && text.endsWith("'")) ||
            (text.startsWith('"') && text.endsWith('"')))) {
      return text.substring(1, text.length - 1);
    }
    final number = num.tryParse(text);
    if (number != null) {
      return number;
    }
    if (text == 'true') {
      return true;
    }
    if (text == 'false') {
      return false;
    }
    return text;
  }

  String _templateText(Object? value) {
    if (value == null) {
      return '';
    }
    if (value is String) {
      return value;
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    try {
      return jsonEncode(value);
    } catch (_) {
      return value.toString();
    }
  }

  /// 展示组件用的取值：支持 `{bind, format}` 对象与字面量。
  Object? resolveNodeValue(Object? value, {Object? item, Object? event}) {
    if (value is Map) {
      final bind = value['bind'];
      if (bind is String) {
        final raw = resolvePath(bind, item: item, event: event);
        final format = value['format'];
        return formatValue(raw, format is String ? format : null);
      }
    }
    return resolveValue(value, item: item, event: event);
  }

  /// 取绑定的原始值（不做 `format`），样式类绑定用。
  Object? resolveBoundValue(Object? value, {Object? item, Object? event}) {
    if (value is Map) {
      final bind = value['bind'];
      if (bind is String) {
        return resolvePath(bind, item: item, event: event);
      }
    }
    return resolveValue(value, item: item, event: event);
  }

  String formatValue(Object? value, String? format) {
    switch (format) {
      case 'firstNonEmpty':
        if (value is List) {
          for (final item in value) {
            if (item is String && item.trim().isNotEmpty) {
              return item;
            }
          }
          return '';
        }
        return value is String ? value : '';
      case 'joinLines':
        if (value is List) {
          return value
              .whereType<String>()
              .where((item) => item.trim().isNotEmpty)
              .join('\n');
        }
        return _stringify(value);
      case 'bytes':
        return value is num ? _formatBytes(value) : _stringify(value);
      case 'percent':
        return value is num ? '${(value * 100).round()}%' : _stringify(value);
      case 'datetime':
        if (value is num) {
          final time = DateTime.fromMillisecondsSinceEpoch(value.toInt())
              .toLocal();
          return '${time.year}-${_pad(time.month)}-${_pad(time.day)} '
              '${_pad(time.hour)}:${_pad(time.minute)}';
        }
        return _stringify(value);
      case 'countdown':
        if (value is num) {
          return _formatCountdown(
            DateTime.fromMillisecondsSinceEpoch(value.toInt())
                .difference(DateTime.now()),
          );
        }
        return _stringify(value);
      case 'duration':
        return value is num
            ? _formatDuration(Duration(milliseconds: value.toInt()))
            : _stringify(value);
      case 'number':
        return value is num ? _formatNumber(value) : _stringify(value);
      case 'currency':
        return value is num ? _formatCurrency(value) : _stringify(value);
      case 'date':
        final date = _parseDate(value);
        if (date == null) {
          return _stringify(value);
        }
        return '${date.year}-${_pad(date.month)}-${_pad(date.day)}';
      case 'relativeTime':
        final relative = _parseDate(value);
        if (relative == null) {
          return _stringify(value);
        }
        return _formatRelativeTime(relative);
      case 'truncate':
        if (value is String) {
          final runes = value.runes.toList(growable: false);
          if (runes.length <= 24) {
            return value;
          }
          return '${String.fromCharCodes(runes.take(24))}…';
        }
        return _stringify(value);
      default:
        return _stringify(value);
    }
  }

  DateTime? _parseDate(Object? value) {
    if (value is num) {
      return DateTime.fromMillisecondsSinceEpoch(value.toInt()).toLocal();
    }
    if (value is String) {
      final parsed = DateTime.tryParse(value.trim());
      return parsed?.toLocal();
    }
    return null;
  }

  String _formatNumber(num value) {
    final fixed = value.toDouble().toStringAsFixed(2);
    final dot = fixed.indexOf('.');
    final integer = dot >= 0 ? fixed.substring(0, dot) : fixed;
    final fraction = dot >= 0
        ? fixed.substring(dot + 1).replaceFirst(RegExp(r'0+$'), '')
        : '';
    final negative = integer.startsWith('-');
    final digits = negative ? integer.substring(1) : integer;
    final grouped = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) {
        grouped.write(',');
      }
      grouped.write(digits[i]);
    }
    final text = fraction.isEmpty
        ? grouped.toString()
        : '${grouped.toString()}.$fraction';
    return negative ? '-$text' : text;
  }

  String _formatCurrency(num value) {
    final fixed = value.toDouble().abs().toStringAsFixed(2);
    final dot = fixed.indexOf('.');
    final integer = fixed.substring(0, dot);
    final fraction = fixed.substring(dot + 1);
    final grouped = StringBuffer();
    for (var i = 0; i < integer.length; i++) {
      if (i > 0 && (integer.length - i) % 3 == 0) {
        grouped.write(',');
      }
      grouped.write(integer[i]);
    }
    final sign = value < 0 ? '-' : '';
    return '$sign¥${grouped.toString()}.$fraction';
  }

  String _formatRelativeTime(DateTime time) {
    final diff = DateTime.now().difference(time);
    final future = diff.isNegative;
    final duration = diff.abs();
    if (duration.inMinutes < 1) {
      return '刚刚';
    }
    if (duration.inMinutes < 60) {
      final minutes = duration.inMinutes;
      return future ? '$minutes 分钟后' : '$minutes 分钟前';
    }
    if (duration.inHours < 24) {
      final hours = duration.inHours;
      return future ? '$hours 小时后' : '$hours 小时前';
    }
    if (duration.inDays < 30) {
      final days = duration.inDays;
      return future ? '$days 天后' : '$days 天前';
    }
    return '${time.year}-${_pad(time.month)}-${_pad(time.day)}';
  }

  /// 倒计时文本：天 / 小时 / 分 / 秒，不足一秒按 0 秒。
  String _formatCountdown(Duration duration) {
    final total = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final days = total ~/ 86400;
    final hours = (total % 86400) ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    if (days > 0) {
      return '$days 天 $hours 小时';
    }
    if (hours > 0) {
      return '$hours 小时 $minutes 分';
    }
    if (minutes > 0) {
      return '$minutes 分 $seconds 秒';
    }
    return '$seconds 秒';
  }

  /// 时长文本：`2 小时 13 分` 这类紧凑形式。
  String _formatDuration(Duration duration) {
    final total = duration.inSeconds < 0 ? 0 : duration.inSeconds;
    final days = total ~/ 86400;
    final hours = (total % 86400) ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    final parts = <String>[];
    if (days > 0) {
      parts.add('$days 天');
    }
    if (hours > 0) {
      parts.add('$hours 小时');
    }
    if (minutes > 0) {
      parts.add('$minutes 分');
    }
    if (parts.isEmpty) {
      parts.add('$seconds 秒');
    }
    return parts.join(' ');
  }

  /// 动作返回的字段级错误合并进 `form['errors']`（保留旧错误，同名覆盖）。
  void _mergeResultFields(PluginActionResult result) {
    if (result.fields.isEmpty) {
      return;
    }
    final merged = <String, String>{};
    final existing = form['errors'];
    if (existing is Map) {
      for (final entry in existing.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String) {
          merged[key] = value;
        }
      }
    }
    for (final entry in result.fields.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) {
        continue;
      }
      merged[key] = entry.value;
    }
    form['errors'] = merged;
  }

  void setFormValue(String bind, Object? value) {
    final Map<String, Object?> root;
    final String relative;
    if (bind.startsWith('form.')) {
      root = form;
      relative = bind.substring('form.'.length);
    } else if (bind.startsWith('local.')) {
      root = local;
      relative = bind.substring('local.'.length);
    } else {
      return;
    }
    final parts = relative.split('.');
    if (parts.isEmpty || parts.first.isEmpty) {
      return;
    }
    var target = root;
    for (var index = 0; index < parts.length - 1; index++) {
      final key = parts[index];
      final next = target[key];
      final map = _asStringMap(next);
      if (map == null) {
        final created = <String, Object?>{};
        target[key] = created;
        target = created;
      } else {
        // 始终换成可变副本：initialForm 里可能是 const/unmodifiable map。
        target[key] = map;
        target = map;
      }
    }
    target[parts.last] = value;
    notifyListeners();
  }

  /// 把一批字段写进 `form`（`ui.set_form` 页面内建动作）。
  ///
  /// 键是相对 `form.` 的字段名（可用 `.` 分层，如 `add.name`）；值先按绑定
  /// 解析，解析不到时按字面量写入。用于按钮打开弹窗这类纯页面交互。
  void setFormFields(Map<String, Object?> fields, {Object? event}) {
    final resolved = resolveValue(fields, event: event);
    final values = resolved is Map<String, Object?>
        ? resolved
        : const <String, Object?>{};
    var changed = false;
    for (final entry in values.entries) {
      final key = entry.key.trim();
      if (key.isEmpty ||
          !RegExp(r'^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)*$').hasMatch(key)) {
        continue;
      }
      setFormValue('form.$key', entry.value);
      changed = true;
    }
    if (changed) {
      notifyListeners();
    }
  }

  /// 校验当前文档里所有可见、`form.*` 绑定的输入字段。
  ///
  /// 错误写入 `form['errors']`（键为去掉 `form.` 前缀的字段路径），无错误时
  /// 写入空 map 清掉旧错误；校验不依赖渲染。
  bool validateForm() {
    final errors = <String, String>{};
    _validateNode(document.root, errors);
    form['errors'] = Map<String, String>.from(errors);
    if (!_disposed) {
      notifyListeners();
    }
    return errors.isEmpty;
  }

  void _validateNode(PluginUiNode node, Map<String, String> errors) {
    if (!isVisible(node.visibleIf)) {
      return;
    }
    final bind = _formBind(node);
    if (bind != null) {
      final message = _validateField(node, bind);
      if (message != null) {
        errors[bind.substring('form.'.length)] = message;
      }
    }
    if (node.type == 'dialog') {
      final raw = node.props['bind'];
      final open = raw is String && resolvePath(raw) == true;
      if (!open) {
        return;
      }
      for (final child in node.children) {
        _validateNode(child, errors);
      }
      return;
    }
    if (node.type == 'tabs') {
      final raw = node.props['bind'];
      if (raw is String &&
          (raw.startsWith('form.') || raw.startsWith('local.'))) {
        final value = resolvePath(raw);
        final parsed = value is num
            ? value.toInt()
            : int.tryParse(value?.toString() ?? '');
        final tabs = node.children;
        if (tabs.isNotEmpty) {
          var index = parsed ?? 0;
          if (index < 0 || index >= tabs.length) {
            index = 0;
          }
          _validateNode(tabs[index], errors);
          return;
        }
      }
      for (final child in node.children) {
        _validateNode(child, errors);
      }
      return;
    }
    for (final child in node.children) {
      _validateNode(child, errors);
    }
  }

  String? _formBind(PluginUiNode node) {
    switch (node.type) {
      case 'textField':
      case 'codeEditor':
      case 'numberField':
      case 'select':
      case 'checkbox':
      case 'radioGroup':
      case 'datePicker':
      case 'timePicker':
        break;
      default:
        return null;
    }
    final raw = node.props['bind'];
    if (raw is String && raw.startsWith('form.')) {
      return raw;
    }
    return null;
  }

  String? _validateField(PluginUiNode node, String bind) {
    final props = node.props;
    final value = resolvePath(bind);
    final required = props['required'] == true;
    if (node.type == 'checkbox') {
      if (required && value != true) {
        return '请勾选此项';
      }
      return null;
    }
    if (required && _isEmpty(value)) {
      return '此项为必填项';
    }
    final text = value == null ? '' : value.toString();
    final hasText = text.trim().isNotEmpty;
    if (node.type == 'textField' || node.type == 'codeEditor') {
      final minLength = props['minLength'];
      if (minLength is num && (hasText || required)) {
        final min = minLength.toInt();
        if (text.runes.length < min) {
          return '至少 $min 个字符';
        }
      }
      final maxLength = props['maxLength'];
      if (maxLength is num && (hasText || required)) {
        final max = maxLength.toInt();
        if (text.runes.length > max) {
          return '不能超过 $max 个字符';
        }
      }
      final pattern = props['pattern'];
      if (pattern is String && pattern.isNotEmpty && hasText) {
        try {
          if (!RegExp(pattern).hasMatch(text)) {
            return '格式不正确';
          }
        } catch (_) {
          // 非法正则不在运行时阻断提交。
        }
      }
    }
    if (node.type == 'numberField') {
      final number = value is num ? value : num.tryParse(text.trim());
      if (number != null) {
        final min = props['min'];
        if (min is num && number < min) {
          return '不能小于 ${_formatRuleNumber(min)}';
        }
        final max = props['max'];
        if (max is num && number > max) {
          return '不能大于 ${_formatRuleNumber(max)}';
        }
      }
    }
    return null;
  }

  String _formatRuleNumber(num value) {
    if (value is int) {
      return value.toString();
    }
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }

  /// 写入列表项模板里 `form.<key>` 绑定的当前项槽位。  ///
  /// 在 `list.item` 内，`form.selected` 表示 `form.selected[index]`；这个
  /// 方法负责把数组复制一份后写入并通知刷新，保证输入控件写回主控制器。
  void setFormListItem(
    String key,
    int index,
    List<String> subPath,
    Object? value,
  ) {
    final current = form[key];
    final list = current is List ? List<Object?>.from(current) : <Object?>[];
    while (list.length <= index) {
      list.add(null);
    }
    if (subPath.isEmpty) {
      list[index] = value;
    } else {
      final root = _copyStringMap(list[index]);
      var node = root;
      for (var i = 0; i < subPath.length - 1; i++) {
        final child = _copyStringMap(node[subPath[i]]);
        node[subPath[i]] = child;
        node = child;
      }
      node[subPath.last] = value;
      list[index] = root;
    }
    form[key] = list;
    notifyListeners();
  }

  Map<String, Object?> _copyStringMap(Object? raw) {
    final result = <String, Object?>{};
    if (raw is Map) {
      for (final entry in raw.entries) {
        if (entry.key is String) {
          result[entry.key as String] = entry.value;
        }
      }
    }
    return result;
  }

  List<Object?> listValue(String bind) {
    final raw = resolvePath(bind);
    if (raw is List) {
      return raw.cast<Object?>();
    }
    return const <Object?>[];
  }

  bool isVisible(PluginUiCondition? condition, {Object? item}) {
    if (condition == null) {
      return true;
    }
    if (condition.op.isComposite) {
      return switch (condition.op) {
        PluginUiConditionOp.all => condition.children.every(
          (child) => isVisible(child, item: item),
        ),
        PluginUiConditionOp.any => condition.children.any(
          (child) => isVisible(child, item: item),
        ),
        PluginUiConditionOp.not =>
          condition.children.isEmpty
              ? true
              : !isVisible(condition.children.first, item: item),
        _ => false,
      };
    }
    final value = resolvePath(condition.path, item: item);
    return switch (condition.op) {
      PluginUiConditionOp.equals => value == condition.value,
      PluginUiConditionOp.notEquals => value != condition.value,
      PluginUiConditionOp.inList => _inList(condition.value, value),
      PluginUiConditionOp.exists =>
        (value != null) == (condition.value == true),
      PluginUiConditionOp.empty => _isEmpty(value) == (condition.value == true),
      PluginUiConditionOp.gt => _compareNumbers(
        value,
        condition.value,
        (a, b) => a > b,
      ),
      PluginUiConditionOp.gte => _compareNumbers(
        value,
        condition.value,
        (a, b) => a >= b,
      ),
      PluginUiConditionOp.lt => _compareNumbers(
        value,
        condition.value,
        (a, b) => a < b,
      ),
      PluginUiConditionOp.lte => _compareNumbers(
        value,
        condition.value,
        (a, b) => a <= b,
      ),
      PluginUiConditionOp.contains => _containsValue(value, condition.value),
      _ => false,
    };
  }

  static bool _compareNumbers(
    Object? value,
    Object? target,
    bool Function(num a, num b) compare,
  ) {
    if (value is! num || target is! num) {
      return false;
    }
    return compare(value, target);
  }

  static bool _containsValue(Object? value, Object? needle) {
    if (value is String && needle is String) {
      return value.contains(needle);
    }
    if (value is List && needle is List) {
      return needle.every(value.contains);
    }
    if (value is List) {
      return value.contains(needle);
    }
    return false;
  }

  /// `disabledIf` 的判定：条件成立时按钮不可用。
  ///
  /// 没有条件时不算禁用。语义与字段名一致：`disabledIf` 命中即禁用。
  bool isDisabledBy(PluginUiCondition? condition) {
    if (condition == null) {
      return false;
    }
    return isVisible(condition);
  }

  bool _inList(Object? list, Object? value) {
    if (list is List) {
      return list.contains(value);
    }
    return false;
  }

  Map<String, Object?>? _asStringMap(Object? value) {
    if (value is! Map) {
      return null;
    }
    final result = <String, Object?>{};
    for (final entry in value.entries) {
      final key = entry.key;
      if (key is String) {
        result[key] = entry.value;
      }
    }
    return result;
  }

  bool _isEmpty(Object? value) {
    if (value == null) {
      return true;
    }
    if (value is String) {
      return value.trim().isEmpty;
    }
    if (value is List) {
      return value.isEmpty;
    }
    if (value is Map) {
      return value.isEmpty;
    }
    return false;
  }

  String _stringify(Object? value) {
    if (value == null) {
      return '';
    }
    if (value is bool) {
      return value ? '是' : '否';
    }
    if (value is num || value is String) {
      return value.toString();
    }
    return '';
  }

  String _formatBytes(num value) {
    const units = <String>['B', 'KB', 'MB', 'GB', 'TB'];
    var size = value.toDouble();
    var unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    final text = unit == 0 ? size.toStringAsFixed(0) : size.toStringAsFixed(1);
    return '$text ${units[unit]}';
  }

  String _pad(int value) => value.toString().padLeft(2, '0');
}

/// 一个等待去抖窗口结束的调用。
final class _PendingDebounce {
  _PendingDebounce({required this.timer, required this.completer});

  final Timer timer;
  final Completer<bool> completer;
}

/// 页面控制器持有的常驻 job：把句柄调用转成进度/失败回调，并管理生命周期。
final class _ControllerJob implements PluginJobHandle {
  _ControllerJob({
    required this.id,
    required this.name,
    required this.action,
    required this.onProgress,
    required this.onFail,
    required this.onFinish,
    this.onCancel,
  });

  @override
  final String id;
  @override
  final String name;
  final String action;
  final void Function(PluginActionProgress progress) onProgress;
  final void Function(
    String message,
    String? code,
    Map<String, Object?> state,
    Map<String, Object?> form,
  )
  onFail;
  final void Function(_ControllerJob job) onFinish;
  final void Function()? onCancel;

  bool _cancelled = false;
  bool _finished = false;

  @override
  bool get isCancelled => _cancelled;

  void _emit({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    onProgress(
      PluginActionProgress(
        action: action,
        state: state,
        form: form,
        toast: toast,
      ),
    );
  }

  @override
  void report({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    if (_finished || _cancelled) {
      return;
    }
    _emit(state: state, form: form, toast: toast);
  }

  @override
  void complete({
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
    String? toast,
  }) {
    if (_finished || _cancelled) {
      return;
    }
    _finished = true;
    _emit(state: state, form: form, toast: toast);
    onFinish(this);
  }

  @override
  void fail(
    String message, {
    String? code,
    Map<String, Object?> state = const <String, Object?>{},
    Map<String, Object?> form = const <String, Object?>{},
  }) {
    if (_finished || _cancelled) {
      return;
    }
    _finished = true;
    onFail(message, code, state, form);
    onFinish(this);
  }

  /// 取消 job：置取消标记、通知宿主动作并结束生命周期。
  void cancel() {
    if (_finished || _cancelled) {
      return;
    }
    _cancelled = true;
    _finished = true;
    onCancel?.call();
    onFinish(this);
  }
}
