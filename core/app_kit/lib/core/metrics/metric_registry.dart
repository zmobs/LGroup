import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app_logger.dart';
import 'metric_descriptor.dart';
import 'metric_value.dart';

/// 读取指标当前值的回调；应为纯读取，不产生副作用。
typedef MetricReader = MetricValue Function();

/// 一条指标来源的注册描述。
///
/// 两种用法：
/// - 拉取型：提供 [listenable]（如 `ChangeNotifier` / `ValueListenable`），
///   该对象通知变化后注册表自动重读 [read] 并只广播真正变化的值；
/// - 推送型：`listenable` 为空，由 owner 在状态变化时调用 [MetricRegistry.publish]。
class MetricRegistration {
  const MetricRegistration({
    required this.descriptor,
    required this.read,
    this.listenable,
  });

  final MetricDescriptor descriptor;
  final MetricReader read;
  final Listenable? listenable;
}

class _MetricEntry {
  _MetricEntry({required this.registration, required this.snapshot});

  MetricRegistration registration;
  MetricSnapshot snapshot;
  Listenable? attachedListenable;
  VoidCallback? attachedListener;
}

/// 进程内指标注册与广播表。
///
/// 只观察、不驱动业务：注册方（owner）提供当前值，订阅方（指示器、任务
/// 前置条件、后续插件 API）只读快照与变化流。不落盘，不跨进程。
class MetricRegistry extends ChangeNotifier {
  MetricRegistry({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  /// 生产默认单例；测试应注入独立实例，避免监听器跨用例泄漏。
  static final MetricRegistry instance = MetricRegistry();

  final DateTime Function() _clock;
  final Map<String, _MetricEntry> _entries = <String, _MetricEntry>{};
  final StreamController<MetricChange> _changes =
      StreamController<MetricChange>.broadcast();
  bool _disposed = false;

  /// 注册或替换一条指标来源。
  ///
  /// 同一个 id 重复注册时按新来源覆盖（支持数据目录切换/服务重建后的重绑）；
  /// owner 变化时只清理旧来源的监听，不保留旧 owner 的归属。
  void register(MetricRegistration registration) {
    _ensureNotDisposed();
    final descriptor = registration.descriptor;
    _validateDescriptor(descriptor);
    final existing = _entries[descriptor.id];
    final previousValue = existing?.snapshot.value;
    _detach(existing);

    final value = _safeRead(registration, fallback: previousValue);
    final revision = (existing?.snapshot.revision ?? 0) + 1;
    final snapshot = MetricSnapshot(
      descriptor: descriptor,
      value: value,
      updatedAt: _clock(),
      revision: revision,
    );
    final entry = _MetricEntry(registration: registration, snapshot: snapshot);
    _entries[descriptor.id] = entry;
    _attach(entry);
    if (existing == null || previousValue != value) {
      _emit(
        MetricChange(
          id: descriptor.id,
          previous: previousValue,
          current: snapshot,
        ),
      );
    } else {
      _notify();
    }
  }

  /// 推送型指标更新当前值。描述符必须先通过 [register] 声明。
  void publish(String id, MetricValue value) {
    _ensureNotDisposed();
    final entry = _entries[id];
    if (entry == null) {
      throw StateError('指标 $id 尚未注册，不能直接 publish');
    }
    _validateValue(entry.registration.descriptor, value);
    if (entry.snapshot.value == value) {
      return;
    }
    final snapshot = MetricSnapshot(
      descriptor: entry.snapshot.descriptor,
      value: value,
      updatedAt: _clock(),
      revision: entry.snapshot.revision + 1,
    );
    final previous = entry.snapshot.value;
    entry.snapshot = snapshot;
    _emit(MetricChange(id: id, previous: previous, current: snapshot));
  }

  /// 当前快照；未注册返回 null。
  MetricSnapshot? read(String id) => _entries[id]?.snapshot;

  bool boolValue(String id, {bool fallback = false}) {
    final value = _entries[id]?.snapshot.value;
    return value is MetricBool ? value.value : fallback;
  }

  int intValue(String id, {int fallback = 0}) {
    final value = _entries[id]?.snapshot.value;
    return value is MetricInt ? value.value : fallback;
  }

  String stringValue(String id, {String fallback = ''}) {
    final value = _entries[id]?.snapshot.value;
    return value is MetricString ? value.value : fallback;
  }

  /// 订阅某个指标的变化；订阅时先补发当前快照，避免晚订阅方丢状态。
  Stream<MetricChange> watch(String id) async* {
    final current = read(id);
    if (current != null) {
      yield MetricChange(id: id, previous: null, current: current);
    }
    yield* _changes.stream.where((change) => change.id == id);
  }

  /// 订阅一组指标的变化；[owner] 为空表示全部。
  Stream<MetricChange> watchWhere({String? owner}) {
    return _changes.stream.where((change) {
      if (owner == null) {
        return true;
      }
      return _entries[change.id]?.snapshot.descriptor.owner == owner;
    });
  }

  /// 导出当前快照列表（按 id 排序）；[publicOnly] 为未来插件出口预留。
  List<MetricSnapshot> snapshots({bool publicOnly = false}) {
    final list = <MetricSnapshot>[
      for (final entry in _entries.values)
        if (!publicOnly || entry.snapshot.descriptor.exposeToPlugins)
          entry.snapshot,
    ]..sort((a, b) => a.descriptor.id.compareTo(b.descriptor.id));
    return List<MetricSnapshot>.unmodifiable(list);
  }

  void unregister(String id) {
    final entry = _entries.remove(id);
    if (entry == null) {
      return;
    }
    _detach(entry);
    _notify();
  }

  /// 取消某个模块注册的全部指标（仪表/页面释放、数据目录切换时用）。
  void unregisterOwner(String owner) {
    final ids = <String>[
      for (final entry in _entries.entries)
        if (entry.value.snapshot.descriptor.owner == owner) entry.key,
    ];
    if (ids.isEmpty) {
      return;
    }
    for (final id in ids) {
      final entry = _entries.remove(id);
      if (entry != null) {
        _detach(entry);
      }
    }
    _notify();
  }

  void _validateDescriptor(MetricDescriptor descriptor) {
    if (descriptor.id.trim().isEmpty) {
      throw ArgumentError.value(descriptor.id, 'id', '指标 id 不能为空');
    }
    if (descriptor.owner.trim().isEmpty) {
      throw ArgumentError.value(descriptor.owner, 'owner', '指标 owner 不能为空');
    }
    if (!descriptor.id.startsWith('${descriptor.owner}.')) {
      throw ArgumentError.value(
        descriptor.id,
        'id',
        '指标 id 必须以 "${descriptor.owner}." 开头',
      );
    }
  }

  void _validateValue(MetricDescriptor descriptor, MetricValue value) {
    final matches = switch (descriptor.kind) {
      MetricKind.boolean => value is MetricBool,
      MetricKind.integer => value is MetricInt,
      MetricKind.number => value is MetricDouble,
      MetricKind.string => value is MetricString,
    };
    if (!matches) {
      throw ArgumentError.value(
        value,
        'value',
        '指标 ${descriptor.id} 的类型是 ${descriptor.kind.name}，与写入值不匹配',
      );
    }
  }

  void _attach(_MetricEntry entry) {
    final listenable = entry.registration.listenable;
    if (listenable == null) {
      return;
    }
    void listener() {
      _refresh(entry);
    }

    entry.attachedListenable = listenable;
    entry.attachedListener = listener;
    listenable.addListener(listener);
  }

  void _detach(_MetricEntry? entry) {
    if (entry == null) {
      return;
    }
    entry.attachedListenable?.removeListener(entry.attachedListener!);
    entry.attachedListenable = null;
    entry.attachedListener = null;
  }

  void _refresh(_MetricEntry entry) {
    if (_disposed || _entries[entry.snapshot.descriptor.id] != entry) {
      return;
    }
    final value = _safeRead(
      entry.registration,
      fallback: entry.snapshot.value,
    );
    if (value == entry.snapshot.value) {
      return;
    }
    final previous = entry.snapshot.value;
    final snapshot = MetricSnapshot(
      descriptor: entry.snapshot.descriptor,
      value: value,
      updatedAt: _clock(),
      revision: entry.snapshot.revision + 1,
    );
    entry.snapshot = snapshot;
    _emit(
      MetricChange(
        id: snapshot.descriptor.id,
        previous: previous,
        current: snapshot,
      ),
    );
  }

  MetricValue _safeRead(
    MetricRegistration registration, {
    required MetricValue? fallback,
  }) {
    try {
      return registration.read();
    } catch (error, stackTrace) {
      AppLogger.instance.warn(
        'Metrics',
        '读取指标 ${registration.descriptor.id} 失败',
        error: error,
        stackTrace: stackTrace,
      );
      if (fallback != null) {
        return fallback;
      }
      return _fallbackFor(registration.descriptor.kind);
    }
  }

  static MetricValue _fallbackFor(MetricKind kind) {
    return switch (kind) {
      MetricKind.boolean => const MetricBool(false),
      MetricKind.integer => const MetricInt(0),
      MetricKind.number => const MetricDouble(0),
      MetricKind.string => const MetricString(''),
    };
  }

  void _emit(MetricChange change) {
    if (_disposed) {
      return;
    }
    _changes.add(change);
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('MetricRegistry 已释放');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _entries.values) {
      _detach(entry);
    }
    _entries.clear();
    unawaited(_changes.close());
    super.dispose();
  }
}
