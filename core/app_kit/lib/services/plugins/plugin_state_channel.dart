import 'package:flutter/foundation.dart';

/// 宿主推给插件页的高频状态通道。
///
/// 与动作返回值不同，通道不经过 QuickJS / JSON，也不触发整页重渲染；
/// 订阅方（如 keyGrid）只重建自己。频率由宿主负责合并，建议不超过 60 次/秒。
abstract interface class PluginStateChannel {
  String get id;
  ValueListenable<Object?> get value;
}

/// 可以把自身暴露成状态通道的会话资源。
///
/// 例如键盘捕获会话在 `pressed` 字段上提供一个通道；插件页只保存 session id，
/// 渲染器通过 [PluginStateChannelProvider] 找回通道。
abstract interface class PluginStateChannelSource {
  PluginStateChannel? channel(String field);
}

/// 按 `pluginId + sessionId + field` 查找状态通道。
abstract interface class PluginStateChannelProvider {
  PluginStateChannel? channelFor({
    required String pluginId,
    required String sessionId,
    String field = 'default',
  });
}

/// 一个可直接写入的通道实现；测试与宿主适配器共用。
final class PluginValueStateChannel implements PluginStateChannel {
  PluginValueStateChannel(this.id, {Object? initialValue})
    : _value = ValueNotifier<Object?>(initialValue);

  @override
  final String id;

  final ValueNotifier<Object?> _value;

  @override
  ValueListenable<Object?> get value => _value;

  /// 发布一帧新值；相同引用不会触发通知。
  void publish(Object? next) {
    if (identical(_value.value, next)) {
      return;
    }
    _value.value = next;
  }

  void dispose() => _value.dispose();
}
