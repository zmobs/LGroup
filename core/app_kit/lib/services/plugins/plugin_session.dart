import 'dart:async';

import '../../core/app_logger.dart';

/// 会话操作失败（数量超限、句柄不存在等）；`message` 可直接展示。
final class PluginSessionException implements Exception {
  const PluginSessionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一次插件动作调用期间（或跨动作）的宿主会话句柄。
///
/// 插件只保存 [id] 字符串；真实资源（SQLite 连接、提权上下文等）留在
/// [value] 里，脚本和 `ui.json` 都拿不到对象本身。
final class PluginSessionHandle {
  const PluginSessionHandle({
    required this.id,
    required this.pluginId,
    required this.kind,
    required this.value,
  });

  final String id;
  final String pluginId;

  /// 资源类型标签（如 `sqlite` / `elevated`），关闭时可据此清理。
  final String kind;

  final Object? value;
}

/// 宿主动作层的会话表：按插件 id 隔离，按句柄 id 查找，销毁时回调释放。
///
/// 一个插件页的绑定调度器持有一份 [PluginSessionStore]，页面销毁（或调度器
/// `dispose`）时统一关闭该插件的会话。插件之间不能互相访问对方的句柄。
final class PluginSessionStore {
  PluginSessionStore({this.maxSessionsPerPlugin = 16});

  final int maxSessionsPerPlugin;

  final Map<String, _PluginSessionEntry> _entries =
      <String, _PluginSessionEntry>{};
  int _sequence = 0;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 当前仍打开的会话句柄。
  Iterable<PluginSessionHandle> get handles =>
      _entries.values.map((entry) => entry.handle);

  /// 某个插件当前打开的会话数。
  int countFor(String pluginId) {
    var count = 0;
    for (final entry in _entries.values) {
      if (entry.handle.pluginId == pluginId) {
        count += 1;
      }
    }
    return count;
  }

  /// 打开一个会话；超过单插件上限时抛 [PluginSessionException]。
  ///
  /// [onDispose] 在 [close] / [closeAll] / [dispose] 时调用一次；异常只记日志。
  PluginSessionHandle open({
    required String pluginId,
    required String kind,
    required Object? value,
    FutureOr<void> Function()? onDispose,
  }) {
    if (_disposed) {
      throw const PluginSessionException('会话表已关闭');
    }
    if (pluginId.trim().isEmpty) {
      throw const PluginSessionException('pluginId 不能为空');
    }
    if (kind.trim().isEmpty) {
      throw const PluginSessionException('会话 kind 不能为空');
    }
    if (countFor(pluginId) >= maxSessionsPerPlugin) {
      throw PluginSessionException('会话数量超过上限（$maxSessionsPerPlugin）');
    }
    final id = 's${++_sequence}';
    final handle = PluginSessionHandle(
      id: id,
      pluginId: pluginId,
      kind: kind,
      value: value,
    );
    _entries[id] = _PluginSessionEntry(handle: handle, onDispose: onDispose);
    return handle;
  }

  /// 按插件 id + 句柄 id 查找；不存在或属于其他插件时返回 null。
  PluginSessionHandle? find(String pluginId, String id) {
    final entry = _entries[id];
    if (entry == null || entry.handle.pluginId != pluginId) {
      return null;
    }
    return entry.handle;
  }

  /// 取会话里保存的资源；`kind` 不匹配时返回 null。
  T? value<T>(String pluginId, String id, {String? kind}) {
    final handle = find(pluginId, id);
    if (handle == null || (kind != null && handle.kind != kind)) {
      return null;
    }
    final value = handle.value;
    return value is T ? value : null;
  }

  /// 关闭指定句柄；不存在或不属于该插件时返回 false。
  Future<bool> close(String pluginId, String id) async {
    final entry = _entries.remove(id);
    if (entry == null || entry.handle.pluginId != pluginId) {
      if (entry != null) {
        // 放回去：不是调用方的会话，不允许跨插件关闭。
        _entries[id] = entry;
      }
      return false;
    }
    await _disposeEntry(entry);
    return true;
  }

  /// 关闭某个插件的全部会话，返回关闭数量。
  Future<int> closeAll(String pluginId) async {
    final targets = <_PluginSessionEntry>[
      for (final entry in _entries.values)
        if (entry.handle.pluginId == pluginId) entry,
    ];
    for (final entry in targets) {
      _entries.remove(entry.handle.id);
    }
    for (final entry in targets) {
      await _disposeEntry(entry);
    }
    return targets.length;
  }

  /// 关闭所有会话；之后的 [open] 会失败。
  Future<void> dispose() async {
    _disposed = true;
    final targets = _entries.values.toList(growable: false);
    _entries.clear();
    for (final entry in targets) {
      await _disposeEntry(entry);
    }
  }

  Future<void> _disposeEntry(_PluginSessionEntry entry) async {
    final onDispose = entry.onDispose;
    if (onDispose == null) {
      return;
    }
    try {
      await onDispose();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'PluginSession',
        '关闭 ${entry.handle.pluginId} 的 ${entry.handle.kind} 会话失败',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

final class _PluginSessionEntry {
  const _PluginSessionEntry({required this.handle, this.onDispose});

  final PluginSessionHandle handle;
  final FutureOr<void> Function()? onDispose;
}
