import 'dart:async';

import '../../core/app_logger.dart';

/// 宿主推送给插件页的一条事件。
///
/// 事件由宿主产生（提醒到点、设备状态变化、宿主动作主动广播等），插件页只
/// 声明订阅；页面不需要发起任何动作调用就能收到。
final class PluginEvent {
  const PluginEvent({
    required this.source,
    required this.name,
    this.payload = const <String, Object?>{},
    this.channel,
    this.timestamp,
  });

  /// 事件源 id（如 `reminder.due`）。
  final String source;

  /// 事件名（如 `due`）；同一个事件源下用名字区分语义。
  final String name;

  /// 可选频道：订阅时带上频道才收得到。
  final String? channel;

  /// 事件负载；只允许 JSON 可序列化的标量、列表与字典。
  final Map<String, Object?> payload;

  /// 事件产生时间。
  final DateTime? timestamp;

  /// 页面 `state.events.<订阅 id>` 里的信封格式。
  ///
  /// 固定形状，插件按 `state.events.<id>.data.<字段>` 取负载，
  /// `name` / `at` 用于显示「什么事件、什么时候到的」。
  Map<String, Object?> toEnvelope() => <String, Object?>{
    'name': name,
    'source': source,
    if (channel != null) 'channel': channel,
    'at': timestamp?.millisecondsSinceEpoch ?? 0,
    'data': Map<String, Object?>.unmodifiable(payload),
  };
}

/// 宿主侧的事件源：把已有的事件流接到 [PluginEventBus]。
///
/// 不想自己实现流时，直接调 [PluginEventBus.publish] 往某个源推事件即可。
abstract interface class PluginEventSource {
  /// 事件源 id；插件在 `ui.json` 的 `subscriptions` 里引用它。
  String get id;

  /// 宿主产生的事件流。
  Stream<PluginEvent> get events;
}

/// 一次订阅的句柄：页面销毁时取消，避免总线继续往已关闭的页面推事件。
final class PluginEventSubscription {
  PluginEventSubscription._(
    this.id,
    this.pluginId,
    this.sourceId,
    this.channel,
    this._controller,
    this._onCancel,
  );

  /// 页面内唯一的订阅 id。
  final String id;

  /// 订阅方插件 id。
  final String pluginId;

  /// 订阅的事件源 id。
  final String sourceId;

  /// 订阅的频道；为空表示订阅该源的全部事件。
  final String? channel;

  final StreamController<PluginEvent> _controller;
  final void Function(PluginEventSubscription) _onCancel;
  bool _cancelled = false;

  /// 订阅是否已取消。
  bool get isCancelled => _cancelled;

  /// 订阅的事件流。
  Stream<PluginEvent> get events => _controller.stream;

  /// 取消订阅；重复调用无副作用。
  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _onCancel(this);
  }
}

/// 宿主事件总线：插件页订阅事件源，宿主主动把事件推给页面。
///
/// 事件流是「宿主 → 页面」的单向通道：
///
/// - 宿主代码调 [publish] 推事件（会顺带声明这个事件源）；
/// - 已有事件流可以调 [register] 接进来；
/// - 插件页在 `ui.json` 里声明 `subscriptions`，页面打开时订阅、销毁时取消。
final class PluginEventBus {
  PluginEventBus() {
    // 内置事件源先声明：插件页在事件真正发生前就能订阅上。
    declare(genericSourceId);
    declare(reminderDueSourceId);
    declare(audioPlaybackSourceId);
  }

  /// 应用内单例：宿主各模块推事件，插件页订阅。
  static final PluginEventBus instance = PluginEventBus();

  /// 通用事件源：宿主动作与宿主代码用 [publish] 往这里广播。
  static const String genericSourceId = 'plugin.event';

  /// 日记提醒到点：提醒触发时宿主推给订阅页面。
  static const String reminderDueSourceId = 'reminder.due';

  /// 音频播放状态：播放 / 暂停 / 进度变化时由播放动作推给订阅页面。
  static const String audioPlaybackSourceId = 'audio.playback';

  final Map<String, StreamController<PluginEvent>> _controllers =
      <String, StreamController<PluginEvent>>{};
  final Map<String, PluginEventSource> _sources = <String, PluginEventSource>{};
  final Map<String, StreamSubscription<PluginEvent>> _sourceSubscriptions =
      <String, StreamSubscription<PluginEvent>>{};
  final Map<String, PluginEventSubscription> _subscriptions =
      <String, PluginEventSubscription>{};
  int _sequence = 0;

  /// 已知的事件源 id。
  Set<String> get sourceIds => _controllers.keys.toSet();

  /// 当前活跃的订阅数量（诊断/测试用）。
  int get subscriptionCount => _subscriptions.length;

  /// 事件源是否已知（已声明或已注册）。
  bool supports(String sourceId) => _controllers.containsKey(sourceId);

  /// 声明一个事件源；重复声明无副作用。
  void declare(String sourceId) {
    if (sourceId.trim().isEmpty) {
      return;
    }
    _controllerFor(sourceId);
  }

  /// 接一个已有的事件流进来；事件流里的事件按源 id 转发给订阅方。
  void register(PluginEventSource source) {
    final id = source.id.trim();
    if (id.isEmpty) {
      return;
    }
    if (_sources.containsKey(id)) {
      throw StateError('事件源重复注册：$id');
    }
    _sources[id] = source;
    final controller = _controllerFor(id);
    _sourceSubscriptions[id] = source.events.listen(
      (event) {
        if (!controller.isClosed) {
          controller.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        AppLogger.instance.warn(
          'PluginEvent',
          '事件源 $id 推送失败',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  /// 注销事件源：断开事件流，已有订阅不再收到新事件。
  void unregister(String sourceId) {
    final subscription = _sourceSubscriptions.remove(sourceId);
    subscription?.cancel();
    _sources.remove(sourceId);
  }

  /// 往事件源推一条事件；事件源不存在时自动声明。
  ///
  /// 推送是异步投递：订阅方的监听回调在微任务里执行，不会阻塞调用方。
  void publish(
    String sourceId, {
    required String name,
    Map<String, Object?> payload = const <String, Object?>{},
    String? channel,
    DateTime? timestamp,
  }) {
    final id = sourceId.trim();
    if (id.isEmpty || name.trim().isEmpty) {
      return;
    }
    final controller = _controllerFor(id);
    if (controller.isClosed) {
      return;
    }
    controller.add(
      PluginEvent(
        source: id,
        name: name.trim(),
        channel: channel?.trim().isEmpty ?? true ? null : channel!.trim(),
        payload: Map<String, Object?>.unmodifiable(payload),
        timestamp: timestamp ?? DateTime.now(),
      ),
    );
  }

  /// 订阅一个事件源；事件源未知时返回 null（页面会给出「事件源不存在」提示）。
  ///
  /// 带频道的订阅只收到频道相同的事件；不带频道的订阅收到该源的全部事件。
  PluginEventSubscription? subscribe({
    required String pluginId,
    required String sourceId,
    String? channel,
  }) {
    final id = sourceId.trim();
    if (id.isEmpty || pluginId.trim().isEmpty) {
      return null;
    }
    if (!supports(id)) {
      return null;
    }
    final normalizedChannel = channel?.trim().isEmpty ?? true
        ? null
        : channel!.trim();
    final controller = StreamController<PluginEvent>();
    final sourceSubscription = _controllerFor(id).stream
        .where(
          (event) =>
              normalizedChannel == null || event.channel == normalizedChannel,
        )
        .listen(
          controller.add,
          onError: (Object error, StackTrace stackTrace) {
            AppLogger.instance.warn(
              'PluginEvent',
              '事件订阅 $id 推送失败',
              error: error,
              stackTrace: stackTrace,
            );
          },
        );
    final subscriptionId = 'sub${++_sequence}';
    late final PluginEventSubscription subscription;
    subscription = PluginEventSubscription._(
      subscriptionId,
      pluginId,
      id,
      normalizedChannel,
      controller,
      (cancelled) {
        unawaited(sourceSubscription.cancel());
        unawaited(controller.close());
        _subscriptions.remove(cancelled.id);
      },
    );
    _subscriptions[subscriptionId] = subscription;
    return subscription;
  }

  /// 按订阅 id 取句柄；不存在时返回 null。
  PluginEventSubscription? subscriptionById(String id) => _subscriptions[id];

  StreamController<PluginEvent> _controllerFor(String sourceId) {
    final existing = _controllers[sourceId];
    if (existing != null) {
      return existing;
    }
    final controller = StreamController<PluginEvent>.broadcast();
    _controllers[sourceId] = controller;
    return controller;
  }

  /// 关闭总线（应用退出时调用）；之后不能再推事件。
  Future<void> dispose() async {
    for (final subscription in _subscriptions.values.toList(growable: false)) {
      subscription.cancel();
    }
    for (final source in _sourceSubscriptions.values.toList(growable: false)) {
      unawaited(source.cancel());
    }
    _sourceSubscriptions.clear();
    _sources.clear();
    for (final controller in _controllers.values.toList(growable: false)) {
      await controller.close();
    }
    _controllers.clear();
  }
}
