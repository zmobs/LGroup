import 'dart:async';

import 'keyboard_music_service.dart';

import 'package:lgroup_plugin_engine/lgroup_plugin_engine.dart';

/// 一次全局键盘捕获事件；与具体插件/音色无关。
final class KeyboardCaptureEvent {
  const KeyboardCaptureEvent({
    required this.vk,
    required this.down,
    this.sound = 'none',
  });

  /// Windows 虚拟键码；插件用 `vk.toString()` 作为 keyGrid 的 cell id。
  final int vk;
  final bool down;
  final String sound;
}

/// 平台键盘捕获端口；测试可注入假实现。
abstract interface class KeyboardCapturePort {
  Stream<KeyboardCaptureEvent> get events;

  Future<bool> start();

  Future<void> stop({String reason});

  Future<Map<String, Object?>?> diagnostics();
}

/// 生产实现：复用现有 `KeyboardMusicService` 的全局钩子与原生音频。
final class SystemKeyboardCapturePort implements KeyboardCapturePort {
  SystemKeyboardCapturePort({KeyboardMusicService? service})
    : _service = service ?? KeyboardMusicService.instance;

  final KeyboardMusicService _service;

  @override
  Stream<KeyboardCaptureEvent> get events => _service.events.map(
    (event) => KeyboardCaptureEvent(
      vk: event.vk,
      down: event.down,
      sound: event.sound,
    ),
  );

  @override
  Future<bool> start() => _service.start();

  @override
  Future<void> stop({String reason = '插件会话结束'}) =>
      _service.stop(reason: reason);

  @override
  Future<Map<String, Object?>?> diagnostics() async {
    final snapshot = _service.diagnostics.value;
    if (snapshot == null) {
      return null;
    }
    return <String, Object?>{
      'running': snapshot.running,
      'hookAlive': snapshot.hookAlive,
      'hookEvents': snapshot.hookEvents,
      'injectedEvents': snapshot.injectedEvents,
      'msSinceLastHook': snapshot.msSinceLastHook,
      'audioRunning': snapshot.audioRunning,
      'audioState': snapshot.audioState,
      'audioWriteFailures': snapshot.audioWriteFailures,
      'audioReopens': snapshot.audioReopens,
    };
  }
}

/// 捕获会话：保存按下集合，并通过 [PluginStateChannelSource] 向 keyGrid 推送。
final class KeyboardCaptureSession implements PluginStateChannelSource {
  KeyboardCaptureSession({required this.pluginId, KeyboardCapturePort? port})
    : _port = port ?? SystemKeyboardCapturePort() {
    _subscription = _port.events.listen(_handleEvent);
  }

  final String pluginId;
  final KeyboardCapturePort _port;
  late final StreamSubscription<KeyboardCaptureEvent> _subscription;

  final PluginValueStateChannel _pressed = PluginValueStateChannel(
    'pressed',
    initialValue: const <String>{},
  );
  final Set<String> _down = <String>{};

  bool _disposed = false;

  Future<bool> start() async {
    if (_disposed) {
      return false;
    }
    final started = await _port.start();
    if (!started) {
      await dispose(reason: '启动失败');
    }
    return started;
  }

  Future<Map<String, Object?>?> diagnostics() async {
    if (_disposed) {
      return null;
    }
    return _port.diagnostics();
  }

  @override
  PluginStateChannel? channel(String field) {
    if (field == 'pressed') {
      return _pressed;
    }
    return null;
  }

  void _handleEvent(KeyboardCaptureEvent event) {
    if (_disposed) {
      return;
    }
    final id = event.vk.toString();
    if (event.down) {
      _down.add(id);
    } else {
      _down.remove(id);
    }
    _pressed.publish(Set<String>.unmodifiable(_down));
  }

  Future<void> dispose({String reason = '插件会话结束'}) async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    await _subscription.cancel();
    _down.clear();
    _pressed.publish(const <String>{});
    _pressed.dispose();
    await _port.stop(reason: reason);
  }
}
