import 'dart:async';
import 'dart:io';

import 'plugin_action.dart';
import 'plugin_dispatchers.dart';
import 'plugin_event_bus.dart';
import 'plugin_host.dart';
import 'plugin_session.dart';

/// 一个由插件实现的能力提供者。
///
/// 插件在 `manifest.provides` 里声明宿主动作 id，并在自己的 `manifest.actions`
/// 里实现同名脚本动作；调用方仍按原动作 id 调用，由宿主解析后路由到这里。
final class PluginCapabilityProvider {
  const PluginCapabilityProvider({
    required this.pluginId,
    required this.name,
    required this.actionId,
    required this.entry,
  });

  final String pluginId;
  final String name;
  final String actionId;
  final PluginHostEntry entry;

  String get id => pluginId;
}

/// 能力提供者的发现与调用。
///
/// 只从已启用的插件目录条目里挑提供者；内置实现（如宿主内置浏览器、内置
/// ffmpeg 组件）不在这里，由各动作的处理器自己作为兜底提供者参与选择。
///
/// 同一个提供者的调度器会按「插件 + 版本 + 数据目录」缓存复用，让有状态动作
/// （如转码 start → status → cancel）在多次调用之间保留脚本运行时状态。
final class PluginCapabilityProviderRegistry {
  PluginCapabilityProviderRegistry({required this.entries});

  final List<PluginHostEntry> Function() entries;

  final Map<String, _CachedProviderDispatcher> _cache =
      <String, _CachedProviderDispatcher>{};

  /// 当前可用、声明提供 [actionId] 并且实现了同名脚本动作的插件。
  List<PluginCapabilityProvider> providersFor(
    String actionId, {
    String? excludePluginId,
  }) {
    final normalized = actionId.trim();
    if (normalized.isEmpty) {
      return const <PluginCapabilityProvider>[];
    }
    final result = <PluginCapabilityProvider>[];
    for (final entry in entries()) {
      if (!entry.enabled || !entry.usable) {
        continue;
      }
      final manifest = entry.manifest;
      if (manifest.id == excludePluginId) {
        continue;
      }
      if (!manifest.provides.contains(normalized)) {
        continue;
      }
      if (!manifest.scriptActions.contains(normalized)) {
        continue;
      }
      if (entry.scriptSource == null) {
        continue;
      }
      result.add(
        PluginCapabilityProvider(
          pluginId: manifest.id,
          name: manifest.name,
          actionId: normalized,
          entry: entry,
        ),
      );
    }
    result.sort((a, b) {
      final byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.pluginId.compareTo(b.pluginId);
    });
    return List<PluginCapabilityProvider>.unmodifiable(result);
  }

  /// 调用提供者自己的同名脚本动作。
  ///
  /// 提供者插件与调用方使用同一数据目录与事件总线；会话表按插件隔离，默认
  /// 使用常驻会话表，让提供者脚本在多次调用之间保持状态。
  Future<PluginActionResult> invoke(
    PluginCapabilityProvider provider,
    String actionId,
    Map<String, Object?> params, {
    required Directory dataDirectory,
    PluginActionReporter? reporter,
    PluginSessionStore? sessions,
    PluginEventBus? events,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final key =
        '${provider.pluginId}@${provider.entry.manifest.version}'
        '@${dataDirectory.path}';
    var cached = _cache[key];
    if (cached != null && !identical(cached.entry, provider.entry)) {
      cached.dispose();
      _cache.remove(key);
      cached = null;
    }
    if (cached == null) {
      final dispatcher = pluginDispatcherForEntry(
        entry: provider.entry,
        dataDirectory: dataDirectory,
        sessions: sessions,
        events: events,
      );
      cached = _CachedProviderDispatcher(
        entry: provider.entry,
        dispatcher: dispatcher,
      );
      _cache[key] = cached;
    }
    try {
      return await cached.dispatcher
          .dispatch(actionId, params, reporter: reporter)
          .timeout(timeout);
    } on TimeoutException {
      return PluginActionResult.failure(
        '提供者「${provider.name}」执行 $actionId 超时',
        code: 'provider_timeout',
      );
    }
  }

  /// 释放全部缓存中的提供者运行时。
  void dispose() {
    for (final cached in _cache.values) {
      cached.dispose();
    }
    _cache.clear();
  }
}

final class _CachedProviderDispatcher {
  const _CachedProviderDispatcher({
    required this.entry,
    required this.dispatcher,
  });

  final PluginHostEntry entry;
  final PluginActionDispatcher dispatcher;

  void dispose() {
    if (dispatcher is DisposablePluginActionDispatcher) {
      (dispatcher as DisposablePluginActionDispatcher).dispose();
    }
  }
}
